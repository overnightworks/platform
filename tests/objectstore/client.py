"""An app's S3 client for bucket_key_reaches_only_its_bucket.sh: botocore with only the environment the app's manifest
holds, the bucket named in the variable that argv names, addressed by path as the apps' adapters do. Every mode first
waits until the endpoint accepts a connection: under an egress policy a fresh Pod can be refused until the policy
controller admits its address.

client.py allowed <bucket variable> <other bucket>: everything the key may do on its bucket, and what it may not.
client.py denied <bucket variable>: every request on the bucket is refused with 403.
client.py put <bucket variable> <object key> and client.py delete <bucket variable> <object key>: a key with write rights
makes and removes the object that read-only reads.
client.py read-only <bucket variable> <object key> <other bucket>: list and get of the object succeed; put, delete, a
multipart create and a copy onto the bucket get 403, and so do list and get of the other bucket.
client.py plant <bucket variable> <set> and client.py clear <bucket variable>: the bucket holds the objects of one set of
the backup's cells (the sets below) and, after clear, no object. The odd keys of a set are made here, since a name with a
space or a newline cannot pass as an argument, and sent as they are, since botocore resolves a `..` segment.
client.py digests <bucket variable>: prints key, size and sha256 of every object the app key reads, as the backup's copy is
compared, without the zero-byte keys that end in a slash, which the copy leaves out.
"""

from __future__ import annotations

import hashlib
import http.client
import os
import socket
import sys
import time
import uuid
from collections.abc import Callable
from typing import TYPE_CHECKING
from urllib.parse import quote, urlsplit

import boto3
from botocore.auth import S3SigV4Auth
from botocore.awsrequest import AWSRequest
from botocore.config import Config
from botocore.exceptions import ClientError

# The stubs are installed only where the client is checked, not where it runs.
if TYPE_CHECKING:
    from mypy_boto3_s3 import S3Client
    from mypy_boto3_s3.type_defs import CompletedPartTypeDef, ListObjectsV2OutputTypeDef

MEBIBYTE = 1024 * 1024
ENDPOINT_WAIT_SECONDS = 60
SEED_BODY = b"read by the backup"
LARGE_KEY = "multipart.bin"
# The set `large`: this many objects of random bytes, 240 MiB together, which a bandwidth-limited copy stages in minutes.
LARGE_OBJECTS = 6
LARGE_OBJECT_BYTES = 40 * MEBIBYTE
# The objects of each set, key to body. `base` is what a Backup copies byte for byte; `change` rewrites one of them to
# the same size, deletes one and adds one; the others are the keys a copy cannot hold whole.
SETS = {
    "base": {
        "plain.bin": b"plain",
        "nested/deeper/spaced name.bin": b"nested",
        "rewritten.bin": b"0123456789",
        "deleted.bin": b"deleted",
    },
    "change": {"rewritten.bin": b"9876543210", "added.bin": b"added"},
    "large": {},
    "clash": {"refused-clash": b"file", "refused-clash/b": b"under"},
    "marker": {"refused-marker/": b"", "refused-marker/x": b"under the marker"},
    "marker-with-bytes": {"refused-bytes/": b"bytes"},
    "newline": {"refused-line\nbreak": b"newline"},
    "long-segment": {"refused-long" + "s" * 244 + "/x": b"long"},
    "dots": {
        "../refused-up": b"up",
        "refused-in/../b": b"inside",
        "/refused-lead": b"lead",
        "refused-x//y": b"empty segment",
        "refused-x/y": b"plain",
    },
}


def wait_for_endpoint() -> None:
    endpoint = urlsplit(os.environ["AWS_ENDPOINT_URL_S3"])
    deadline = time.monotonic() + ENDPOINT_WAIT_SECONDS
    while True:
        try:
            socket.create_connection((endpoint.hostname, endpoint.port), timeout=2).close()
            return
        except OSError as error:
            if time.monotonic() >= deadline:
                raise SystemExit(f"FAIL: {endpoint.netloc} accepted no connection within {ENDPOINT_WAIT_SECONDS} s: {error}") from error
        time.sleep(1)


def status_of(error: ClientError) -> int:
    if "ResponseMetadata" not in error.response:
        raise error
    return error.response["ResponseMetadata"]["HTTPStatusCode"]


def error_of(error: ClientError) -> str:
    """Garage's S3 error code and message, with the access key id its 403 messages quote left out."""
    block = error.response.get("Error", {})
    message = str(block.get("Message", ""))
    access_key_id = os.environ.get("AWS_ACCESS_KEY_ID")
    if access_key_id:
        message = message.replace(access_key_id, "<access key id>")
    return f"{block.get('Code', 'no code')}: {message}"


def require(condition: bool, description: str) -> None:
    if not condition:
        raise SystemExit(f"FAIL: {description}")


def refused_with(status: int, description: str, call: Callable[[], object]) -> None:
    try:
        call()
    except ClientError as error:
        if status_of(error) != status:
            raise SystemExit(f"FAIL: {description}: answered {status_of(error)} ({error_of(error)}), not {status}") from error
        print(f"ok: {description}: {status}")
        return
    raise SystemExit(f"FAIL: {description}: succeeded, not {status}")


def refused_put(client: S3Client, bucket: str, key: str, description: str) -> None:
    refused_with(403, description, lambda: client.put_object(Bucket=bucket, Key=key, Body=b"x"))
    # The store refuses before botocore sends the body it declared (Expect: 100-continue), yet botocore keeps the
    # connection, where the store can read the next request's first byte as that body.
    client.close()


def multipart_put(client: S3Client, bucket: str, key: str) -> None:
    upload = client.create_multipart_upload(Bucket=bucket, Key=key)["UploadId"]
    parts: list[CompletedPartTypeDef] = []
    for number, body in enumerate([b"a" * (5 * MEBIBYTE), b"b" * MEBIBYTE], start=1):
        etag = client.upload_part(Bucket=bucket, Key=key, UploadId=upload, PartNumber=number, Body=body)["ETag"]
        parts.append({"PartNumber": number, "ETag": etag})
    client.complete_multipart_upload(Bucket=bucket, Key=key, UploadId=upload, MultipartUpload={"Parts": parts})


def exact_request(method: str, bucket: str, key: str, body: bytes = b"") -> None:
    """One signed request on the key as given, since botocore resolves `..` and `//` in a key's path."""
    endpoint = urlsplit(os.environ["AWS_ENDPOINT_URL_S3"])
    path = f"/{bucket}/{quote(key, safe='/')}"
    request = AWSRequest(
        method=method,
        url=f"{endpoint.scheme}://{endpoint.netloc}{path}",
        data=body,
        headers={"x-amz-content-sha256": hashlib.sha256(body).hexdigest()},
    )
    credentials = boto3.session.Session().get_credentials()
    if credentials is None or endpoint.hostname is None:
        raise SystemExit("FAIL: the environment holds no credentials or no endpoint host")
    S3SigV4Auth(credentials.get_frozen_credentials(), "s3", os.environ["AWS_DEFAULT_REGION"]).add_auth(request)
    connection = http.client.HTTPConnection(endpoint.hostname, endpoint.port)
    connection.request(method, path, body, dict(request.headers))
    status = connection.getresponse().status
    connection.close()
    require(status < 300, f"{method} of an object answered {status}")


def keys_in(listing: ListObjectsV2OutputTypeDef) -> list[str]:
    keys: list[str] = []
    for item in listing.get("Contents", []):
        if "Key" not in item:
            raise SystemExit("FAIL: a listing holds an object without a key")
        keys.append(item["Key"])
    return keys


def keys_of(client: S3Client, bucket: str) -> list[str]:
    return [key for page in client.get_paginator("list_objects_v2").paginate(Bucket=bucket) for key in keys_in(page)]


def plant(client: S3Client, bucket: str, name: str) -> None:
    require(name in SETS, f"the set {name} is unknown")
    for key, body in SETS[name].items():
        exact_request("PUT", bucket, key, body)
    if name == "base":
        multipart_put(client, bucket, LARGE_KEY)
    if name == "change":
        exact_request("DELETE", bucket, "deleted.bin")
    if name == "large":
        for index in range(LARGE_OBJECTS):
            client.put_object(Bucket=bucket, Key=f"large-object-{index}.bin", Body=os.urandom(LARGE_OBJECT_BYTES))
    print(f"ok: planted the set {name}: {len(SETS[name]) + (name == 'base') + (LARGE_OBJECTS if name == 'large' else 0)} objects")


def clear(client: S3Client, bucket: str) -> None:
    for key in keys_of(client, bucket):
        exact_request("DELETE", bucket, key)
    require(keys_of(client, bucket) == [], "the bucket still holds objects")
    print("ok: the bucket holds no object")


def digests(client: S3Client, bucket: str) -> None:
    for key in sorted(keys_of(client, bucket)):
        body = client.get_object(Bucket=bucket, Key=key)["Body"].read()
        if key.endswith("/") and not body:
            continue
        print(f"{len(body)}\t{hashlib.sha256(body).hexdigest()}\t{key}")


def allowed(client: S3Client, bucket: str, other_bucket: str) -> None:
    prefix = f"cell-{uuid.uuid4().hex}/"
    small, large = prefix + "small", prefix + "large"
    client.put_object(Bucket=bucket, Key=small, Body=b"0123456789")
    require(client.get_object(Bucket=bucket, Key=small)["Body"].read() == b"0123456789", "the small object came back changed")
    print("ok: put and get of a small object")
    multipart_put(client, bucket, large)
    require(client.head_object(Bucket=bucket, Key=large)["ContentLength"] == 6 * MEBIBYTE, "the multipart object has another size")
    print("ok: multipart put of 6 MiB in two parts, and head")
    ranged = client.get_object(Bucket=bucket, Key=large, Range=f"bytes={5 * MEBIBYTE - 2}-{5 * MEBIBYTE + 1}")
    require(ranged["ResponseMetadata"]["HTTPStatusCode"] == 206, "a ranged get did not answer 206")
    require(ranged["Body"].read() == b"aabb", "a ranged get across the part boundary returned other bytes")
    print("ok: ranged get answers 206 with the bytes across the boundary of two parts")
    listed = keys_in(client.list_objects_v2(Bucket=bucket, Prefix=prefix))
    require(sorted(listed) == [large, small], f"a list by prefix returned {listed}")
    print("ok: list by prefix")
    for key in (small, large):
        client.delete_object(Bucket=bucket, Key=key)
        refused_with(404, f"head of the deleted {key[len(prefix):]}", lambda key=key: client.head_object(Bucket=bucket, Key=key))
    refused_put(client, other_bucket, "x", "put to another bucket")
    refused_with(403, "list of another bucket", lambda: client.list_objects_v2(Bucket=other_bucket))
    refused_with(403, "making a bucket", lambda: client.create_bucket(Bucket=f"made-{uuid.uuid4().hex[:12]}"))
    refused_with(
        403,
        "a lifecycle rule on its own bucket",
        lambda: client.put_bucket_lifecycle_configuration(
            Bucket=bucket,
            LifecycleConfiguration={"Rules": [{"ID": "expire", "Status": "Enabled", "Filter": {"Prefix": ""}, "Expiration": {"Days": 1}}]},
        ),
    )


def denied(client: S3Client, bucket: str) -> None:
    refused_put(client, bucket, "x", "put to the bucket")
    refused_with(403, "list of the bucket", lambda: client.list_objects_v2(Bucket=bucket))


def read_only(client: S3Client, bucket: str, key: str, other_bucket: str) -> None:
    listed = keys_in(client.list_objects_v2(Bucket=bucket))
    require(key in listed, "the list of the bucket lacks the object")
    print("ok: list of the bucket")
    require(client.get_object(Bucket=bucket, Key=key)["Body"].read() == SEED_BODY, "the object came back changed")
    print("ok: get of the object")
    refused_put(client, bucket, f"{key}-written", "put to the bucket")
    refused_with(403, "delete of the object", lambda: client.delete_object(Bucket=bucket, Key=key))
    refused_with(403, "a multipart create on the bucket", lambda: client.create_multipart_upload(Bucket=bucket, Key=f"{key}-parts"))
    refused_with(
        403,
        "a copy onto the bucket",
        lambda: client.copy_object(Bucket=bucket, Key=f"{key}-copy", CopySource={"Bucket": bucket, "Key": key}),
    )
    refused_with(403, "list of another bucket", lambda: client.list_objects_v2(Bucket=other_bucket))
    refused_with(403, "get from another bucket", lambda: client.get_object(Bucket=other_bucket, Key=key))


def main(arguments: list[str]) -> None:
    mode, bucket_variable = arguments[0], arguments[1]
    client: S3Client = boto3.client("s3", config=Config(s3={"addressing_style": "path"}))
    bucket = os.environ[bucket_variable]
    wait_for_endpoint()
    if mode == "allowed":
        allowed(client, bucket, arguments[2])
    elif mode == "denied":
        denied(client, bucket)
    elif mode == "put":
        client.put_object(Bucket=bucket, Key=arguments[2], Body=SEED_BODY)
        print("ok: put of the object")
    elif mode == "delete":
        client.delete_object(Bucket=bucket, Key=arguments[2])
        print("ok: delete of the object")
    elif mode == "read-only":
        read_only(client, bucket, arguments[2], arguments[3])
    elif mode == "plant":
        plant(client, bucket, arguments[2])
    elif mode == "clear":
        clear(client, bucket)
    elif mode == "digests":
        digests(client, bucket)
    else:
        raise SystemExit(f"FAIL: the mode {mode} is unknown")


if __name__ == "__main__":
    main(sys.argv[1:])
