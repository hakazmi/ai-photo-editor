"""S3 (one private bucket): inputs/ (deleted when the job ends; 3-day lifecycle backup) and results/ (3-day lifecycle);
library/ (cloud library, off) has no rule. Tests swap in a fake."""
from __future__ import annotations

from . import config

_storage = None


class S3Storage:
    def __init__(self, bucket: str):
        import boto3
        from botocore.config import Config

        self.bucket = bucket
        self.s3 = boto3.client("s3", region_name=config.REGION,
                               config=Config(signature_version="s3v4", s3={"addressing_style": "virtual"}))

    def presign_put(self, key: str, content_type: str, expires: int, content_length: int | None = None) -> str:
        params = {"Bucket": self.bucket, "Key": key, "ContentType": content_type}
        if content_length is not None:
            params["ContentLength"] = content_length
        return self.s3.generate_presigned_url("put_object", Params=params, ExpiresIn=expires)

    def presign_get(self, key: str, expires: int) -> str:
        return self.s3.generate_presigned_url("get_object", Params={"Bucket": self.bucket, "Key": key},
                                              ExpiresIn=expires)

    def size(self, key: str) -> int | None:
        """Object size, or None when it doesn't exist."""
        try:
            return self.s3.head_object(Bucket=self.bucket, Key=key)["ContentLength"]
        except self.s3.exceptions.ClientError as e:
            if e.response.get("Error", {}).get("Code") in ("404", "NoSuchKey", "NotFound"):
                return None
            raise

    def get(self, key: str) -> bytes:
        return self.s3.get_object(Bucket=self.bucket, Key=key)["Body"].read()

    def put(self, key: str, data: bytes, content_type: str) -> None:
        self.s3.put_object(Bucket=self.bucket, Key=key, Body=data, ContentType=content_type)

    def copy(self, source: str, dest: str) -> None:
        self.s3.copy_object(Bucket=self.bucket, Key=dest, CopySource={"Bucket": self.bucket, "Key": source})

    def delete(self, key: str) -> None:
        self.s3.delete_object(Bucket=self.bucket, Key=key)

    def keys(self, prefix: str) -> list[str]:
        paginator = self.s3.get_paginator("list_objects_v2")
        return [o["Key"] for page in paginator.paginate(Bucket=self.bucket, Prefix=prefix)
                for o in page.get("Contents", [])]

    def delete_prefix(self, prefix: str) -> int:
        deleted = 0
        paginator = self.s3.get_paginator("list_objects_v2")
        for page in paginator.paginate(Bucket=self.bucket, Prefix=prefix):
            keys = [{"Key": o["Key"]} for o in page.get("Contents", [])]
            if keys:
                self.s3.delete_objects(Bucket=self.bucket, Delete={"Objects": keys, "Quiet": True})
                deleted += len(keys)
        return deleted


def storage():
    global _storage
    if _storage is None:
        _storage = S3Storage(config.BUCKET)
    return _storage


def use(fake) -> None:
    """Tests only."""
    global _storage
    _storage = fake
