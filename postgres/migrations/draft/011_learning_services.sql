BEGIN;

CREATE FUNCTION start_learning_attempt(account_id bigint, version_id bigint, requested_level_id bigint, attempt_uuid uuid)
RETURNS bigint LANGUAGE plpgsql AS $$
DECLARE
    version course_version%ROWTYPE;
    selected_level level%ROWTYPE;
    existing learning_attempt%ROWTYPE;
    attempt_id_value bigint;
    is_mastery boolean := requested_level_id IS NULL;
BEGIN
    PERFORM 1 FROM user_account WHERE id=account_id AND status='ACTIVE' FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Active account required' USING ERRCODE='23514'; END IF;
    SELECT * INTO existing FROM learning_attempt WHERE public_uuid=attempt_uuid;
    IF FOUND THEN
        IF (existing.user_id,existing.course_version_id,existing.level_id)
            IS DISTINCT FROM (account_id,version_id,requested_level_id) THEN
            RAISE EXCEPTION 'Attempt UUID reused with another context' USING ERRCODE='23514';
        END IF;
        RETURN existing.id;
    END IF;
    SELECT * INTO STRICT version FROM course_version WHERE id=version_id;
    IF version.status<>'PUBLISHED' THEN RAISE EXCEPTION 'Published course required' USING ERRCODE='23514'; END IF;
    IF is_mastery THEN
        IF EXISTS (SELECT 1 FROM level l WHERE l.course_version_id=version_id AND NOT EXISTS (
            SELECT 1 FROM level_progress p WHERE p.level_id=l.id AND p.user_id=account_id
        )) THEN
            RAISE EXCEPTION 'Complete the version levels before mastery' USING ERRCODE='23514';
        END IF;
    ELSE
        SELECT * INTO STRICT selected_level FROM level WHERE id=requested_level_id AND course_version_id=version_id;
        IF EXISTS (SELECT 1 FROM level l WHERE l.course_version_id=version_id AND l.position<selected_level.position
            AND NOT EXISTS (SELECT 1 FROM level_progress p WHERE p.level_id=l.id AND p.user_id=account_id)) THEN
            RAISE EXCEPTION 'Earlier levels are locked' USING ERRCODE='23514';
        END IF;
    END IF;
    INSERT INTO course_enrollment(user_id,course_id) VALUES(account_id,version.course_id) ON CONFLICT DO NOTHING;
    INSERT INTO learning_attempt(public_uuid,user_id,course_version_id,level_id,kind,item_count)
    VALUES(attempt_uuid,account_id,version_id,requested_level_id,
        CASE WHEN is_mastery THEN 'MASTERY' ELSE 'LEVEL' END, CASE WHEN is_mastery THEN 20 ELSE 10 END)
    RETURNING id INTO attempt_id_value;
    IF is_mastery THEN
        INSERT INTO attempt_item(attempt_id,sequence_no,revision_uuid)
        SELECT attempt_id_value,row_number() OVER ()::smallint,revision_uuid FROM (
            SELECT revision_uuid FROM mastery_pool_item WHERE course_version_id=version_id ORDER BY random() LIMIT 20
        ) selected;
    ELSE
        INSERT INTO attempt_item(attempt_id,sequence_no,revision_uuid)
        SELECT attempt_id_value,position,revision_uuid FROM level_item_ref WHERE level_id=requested_level_id ORDER BY position;
    END IF;
    IF (SELECT count(*) FROM attempt_item WHERE attempt_id=attempt_id_value)<>(CASE WHEN is_mastery THEN 20 ELSE 10 END) THEN
        RAISE EXCEPTION 'Incomplete attempt manifest' USING ERRCODE='23514';
    END IF;
    RETURN attempt_id_value;
END;
$$;

CREATE FUNCTION record_attempt_answer(
    account_id bigint, item_id bigint, answer_key uuid, submitted jsonb, evaluated_correct boolean
) RETURNS bigint LANGUAGE plpgsql AS $$
DECLARE
    attempt learning_attempt%ROWTYPE;
    item attempt_item%ROWTYPE;
    previous attempt_answer%ROWTYPE;
    answer_id_value bigint;
    new_errors integer;
    new_correct integer;
    answered_count integer;
    new_status varchar(15);
    new_score numeric(5,2);
    activities numeric(5,2);
    mastery numeric(5,2);
    all_passed boolean;
    first_result numeric(5,2);
    count_attempts integer;
BEGIN
    -- Only the trusted backend supplies evaluated_correct after reading answer_spec.
    PERFORM 1 FROM user_account WHERE id=account_id AND status='ACTIVE' FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Active account required' USING ERRCODE='23514'; END IF;
    SELECT * INTO STRICT item FROM attempt_item WHERE id=item_id;
    SELECT * INTO STRICT attempt FROM learning_attempt WHERE id=item.attempt_id AND user_id=account_id FOR UPDATE;
    SELECT * INTO previous FROM attempt_answer WHERE idempotency_key=answer_key OR attempt_item_id=item_id;
    IF FOUND THEN
        IF previous.idempotency_key<>answer_key OR previous.attempt_item_id<>item_id
            OR previous.submitted_answer IS DISTINCT FROM submitted THEN
            RAISE EXCEPTION 'Answer idempotency conflict' USING ERRCODE='23514';
        END IF;
        RETURN previous.id;
    END IF;
    IF attempt.status<>'IN_PROGRESS' THEN RAISE EXCEPTION 'Attempt is closed' USING ERRCODE='23514'; END IF;
    IF EXISTS (SELECT 1 FROM attempt_item i WHERE i.attempt_id=attempt.id AND i.sequence_no<item.sequence_no
        AND NOT EXISTS (SELECT 1 FROM attempt_answer a WHERE a.attempt_item_id=i.id)) THEN
        RAISE EXCEPTION 'Answer earlier items first' USING ERRCODE='23514';
    END IF;
    INSERT INTO attempt_answer(attempt_item_id,idempotency_key,submitted_answer,is_correct)
    VALUES(item_id,answer_key,submitted,evaluated_correct) RETURNING id INTO answer_id_value;
    new_errors := attempt.errors + CASE WHEN evaluated_correct THEN 0 ELSE 1 END;
    new_correct := attempt.correct_count + CASE WHEN evaluated_correct THEN 1 ELSE 0 END;
    answered_count := new_errors + new_correct;
    new_status := CASE WHEN new_errors=3 THEN 'FAILED' WHEN answered_count=attempt.item_count THEN 'PASSED' ELSE 'IN_PROGRESS' END;
    new_score := CASE WHEN new_status<>'IN_PROGRESS' THEN round(100.0*new_correct/attempt.item_count,2) END;
    UPDATE learning_attempt SET errors=new_errors,lives_remaining=3-new_errors,correct_count=new_correct,
        status=new_status,score=new_score,
        stars=CASE WHEN kind='LEVEL' AND new_status='PASSED' THEN 5-new_errors END,
        finished_at=CASE WHEN new_status<>'IN_PROGRESS' THEN statement_timestamp() END
    WHERE id=attempt.id;
    IF new_status<>'IN_PROGRESS' THEN
        IF attempt.kind='LEVEL' THEN
            SELECT coalesce(a.score,round(100.0*a.correct_count/a.item_count,2)) INTO first_result FROM learning_attempt a
            WHERE a.user_id=account_id AND a.level_id=attempt.level_id AND a.status<>'IN_PROGRESS'
            ORDER BY a.started_at,a.id LIMIT 1;
            SELECT count(*) INTO count_attempts FROM learning_attempt a
            WHERE a.user_id=account_id AND a.level_id=attempt.level_id;
            IF new_status='PASSED' THEN
                INSERT INTO level_progress(user_id,level_id,best_stars,best_score,best_attempt_id,first_score,attempts_count)
                VALUES(account_id,attempt.level_id,5-new_errors,new_score,attempt.id,first_result,count_attempts)
                ON CONFLICT(user_id,level_id) DO UPDATE SET
                    best_stars=greatest(level_progress.best_stars,EXCLUDED.best_stars),
                    best_score=greatest(level_progress.best_score,EXCLUDED.best_score),
                    best_attempt_id=CASE WHEN EXCLUDED.best_score>level_progress.best_score THEN EXCLUDED.best_attempt_id ELSE level_progress.best_attempt_id END,
                    attempts_count=EXCLUDED.attempts_count;
            ELSE
                UPDATE level_progress SET attempts_count=count_attempts WHERE user_id=account_id AND level_id=attempt.level_id;
            END IF;
        END IF;
        SELECT round(avg(p.best_score),2),count(p.level_id)=count(l.id) INTO activities,all_passed
        FROM level l LEFT JOIN level_progress p ON p.level_id=l.id AND p.user_id=account_id
        WHERE l.course_version_id=attempt.course_version_id;
        IF NOT all_passed THEN activities := NULL; END IF;
        SELECT max(a.score) INTO mastery FROM learning_attempt a
        WHERE a.user_id=account_id AND a.course_version_id=attempt.course_version_id AND a.kind='MASTERY' AND a.status='PASSED';
        INSERT INTO course_progress(user_id,course_version_id,mastery_status,activities_score,best_mastery_score,course_score,completed_at,mastered_at)
        SELECT account_id,v.id,
            CASE WHEN mastery IS NOT NULL THEN 'PASSED' WHEN all_passed THEN 'AVAILABLE' ELSE 'LOCKED' END,
            activities,mastery,round((v.activities_weight*activities+v.exam_weight*mastery)/100,2),
            CASE WHEN all_passed THEN statement_timestamp() END,CASE WHEN mastery IS NOT NULL THEN statement_timestamp() END
        FROM course_version v WHERE v.id=attempt.course_version_id
        ON CONFLICT(user_id,course_version_id) DO UPDATE SET
            mastery_status=EXCLUDED.mastery_status,activities_score=EXCLUDED.activities_score,
            best_mastery_score=EXCLUDED.best_mastery_score,course_score=EXCLUDED.course_score,
            completed_at=coalesce(course_progress.completed_at,EXCLUDED.completed_at),
            mastered_at=coalesce(course_progress.mastered_at,EXCLUDED.mastered_at);
    END IF;
    RETURN answer_id_value;
END;
$$;

COMMIT;
