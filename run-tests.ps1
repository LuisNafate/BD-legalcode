param(
    [string]$PostgresImage = 'postgres:17-alpine',
    [string]$MongoImage = 'mongo:8.0'
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$testId = [guid]::NewGuid().ToString('N').Substring(0,12)
$postgresName = "legalcode-test-pg-$testId"
$mongoName = "legalcode-test-mongo-$testId"
$testPassword = [guid]::NewGuid().ToString('N')
$sqlRoot = (Resolve-Path (Join-Path $PSScriptRoot 'postgres')).Path
$savedEnvironment = @{}
foreach ($key in @('POSTGRES_DSN','MONGO_URI','MONGO_TEST_DB')) {
    $savedEnvironment[$key] = [Environment]::GetEnvironmentVariable($key, 'Process')
}

try {
    docker run -d --rm --name $postgresName -p '127.0.0.1::5432' -e "POSTGRES_PASSWORD=$testPassword" -e POSTGRES_DB=legalcode_test --mount "type=bind,source=$sqlRoot,target=/sql,readonly" $PostgresImage | Out-Null
    docker run -d --rm --name $mongoName -p '127.0.0.1::27017' $MongoImage --bind_ip_all | Out-Null
    $postgresPort = (docker port $postgresName 5432/tcp) -replace '^.*:', ''
    $mongoPort = (docker port $mongoName 27017/tcp) -replace '^.*:', ''
    $env:POSTGRES_DSN = "postgresql://postgres:$testPassword@127.0.0.1:$postgresPort/legalcode_test"
    $env:MONGO_URI = "mongodb://127.0.0.1:$mongoPort/?serverSelectionTimeoutMS=30000"
    $env:MONGO_TEST_DB = "legalcode_test_$testId"

    uv run --python 3.12 --with 'psycopg[binary]' --with pymongo python (Join-Path $PSScriptRoot 'tools/wait_database.py')
    if ($LASTEXITCODE) { throw 'The test databases did not become ready' }
    uv run --python 3.12 --with 'psycopg[binary]' --with pymongo python (Join-Path $PSScriptRoot 'tests/test_system.py')
    if ($LASTEXITCODE) { throw 'Database integration failed' }
    foreach ($test in @('hito1_constraints.sql','hito1_idempotency.sql','hito1_outbox.sql')) {
        docker exec $postgresName psql -q -X -v ON_ERROR_STOP=1 -U postgres -d legalcode_test -f "/sql/tests/$test"
        if ($LASTEXITCODE) { throw "SQL test failed: $test" }
    }
    Write-Output 'PASS: PostgreSQL 17, MongoDB 8, business constraints and integration suites'
}
finally {
    # Only these uniquely named disposable containers belong to this execution.
    $PSNativeCommandUseErrorActionPreference = $false
    docker stop $postgresName $mongoName 2>$null | Out-Null
    foreach ($key in $savedEnvironment.Keys) {
        [Environment]::SetEnvironmentVariable($key, $savedEnvironment[$key], 'Process')
    }
}
