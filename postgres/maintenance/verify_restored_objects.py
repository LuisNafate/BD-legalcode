"""Read-only check of current objects in a restored S3-compatible bucket."""

import argparse
import hashlib
import hmac
import json
import os
import re
import sys
from pathlib import Path


def suppressed_object_keys(raw: bytes, sha256: str, bucket: str) -> list[str]:
    if not re.fullmatch(r"[0-9a-fA-F]{64}", sha256) or not hmac.compare_digest(
        hashlib.sha256(raw).hexdigest(), sha256.lower()
    ):
        raise ValueError("La huella del manifiesto no coincide.")
    data = json.loads(raw)
    if not isinstance(data, dict) or set(data) != {"bucket", "object_keys"}:
        raise ValueError("Formato de manifiesto inválido.")
    keys = data["object_keys"]
    if data["bucket"] != bucket or not isinstance(keys, list) or any(
        not isinstance(key, str) or not 0 < len(key.encode()) <= 1024 for key in keys
    ):
        raise ValueError("Destino o claves de objeto inválidos.")
    if len(set(keys)) != len(keys):
        raise ValueError("El manifiesto contiene claves repetidas.")
    return keys


def restored_object_count(s3, bucket: str, keys: list[str]) -> int:
    from botocore.exceptions import ClientError

    s3.head_bucket(Bucket=bucket)
    found = 0
    for key in keys:
        try:
            s3.head_object(Bucket=bucket, Key=key)
        except ClientError as exc:
            status = exc.response.get("ResponseMetadata", {}).get("HTTPStatusCode")
            code = exc.response.get("Error", {}).get("Code")
            if status != 404 or code not in {"404", "NoSuchKey", "NotFound"}:
                raise
        else:
            found += 1
    return found


def main() -> int:
    import boto3
    from botocore.exceptions import BotoCoreError, ClientError
    from botocore.config import Config

    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("manifest", type=Path)
    parser.add_argument("--sha256", required=True)
    parser.add_argument("--bucket", required=True, help="Bucket de restauración aislado")
    args = parser.parse_args()
    try:
        keys = suppressed_object_keys(args.manifest.read_bytes(), args.sha256, args.bucket)
        with boto3.client(
            "s3",
            endpoint_url=os.getenv("LEGALCODE_OBJECT_ENDPOINT"),
            config=Config(connect_timeout=5, read_timeout=5),
        ) as storage:
            violations = restored_object_count(storage, args.bucket, keys)
    except (BotoCoreError, ClientError, ValueError, OSError):
        print("Restauración bloqueada: no se pudo verificar el manifiesto o el bucket.", file=sys.stderr)
        return 2
    if violations:
        print(f"Restauración bloqueada: {violations} objetos suprimidos reaparecieron.")
        return 1
    print(f"Objetos vigentes conformes para {len(keys)} claves del manifiesto externo.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
