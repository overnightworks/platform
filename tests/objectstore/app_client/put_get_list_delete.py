"""An app's S3 client for the app-garage job: boto3 with no endpoint, region or key argument, addressed by path,
putting, getting, listing and deleting one object in the bucket that BUCKET names."""

import os
from typing import TYPE_CHECKING

import boto3
from botocore.config import Config

if TYPE_CHECKING:
    from mypy_boto3_s3 import S3Client


def require(condition: bool, failure: str) -> None:
    if not condition:
        raise SystemExit(failure)


def main() -> None:
    client: S3Client = boto3.client("s3", config=Config(s3={"addressing_style": "path"}))
    bucket = os.environ["BUCKET"]
    client.put_object(Bucket=bucket, Key="probe/object", Body=b"payload")
    require(
        client.get_object(Bucket=bucket, Key="probe/object")["Body"].read() == b"payload", "the object read back differs"
    )
    require(
        [item.get("Key") for item in client.list_objects_v2(Bucket=bucket).get("Contents", [])] == ["probe/object"],
        "the bucket does not list exactly the object",
    )
    client.delete_object(Bucket=bucket, Key="probe/object")
    require("Contents" not in client.list_objects_v2(Bucket=bucket), "the bucket still lists the deleted object")
    print("put, get, list and delete passed")


if __name__ == "__main__":
    main()
