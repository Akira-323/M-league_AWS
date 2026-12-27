import csv
import io
import json
import os
from datetime import datetime, timezone
from decimal import Decimal, InvalidOperation, ROUND_HALF_UP
import boto3

s3 = boto3.client("s3")
dynamodb = boto3.resource("dynamodb")
table = dynamodb.Table(os.environ["TABLE_NAME"])

MISSING_TOKENS = {"", "-", "ー", "−", "—", "―"}
TARGET_COLS = list(range(9, 41))


def parse_participation_score(val: str):
    s = (val or "").strip()
    if s in MISSING_TOKENS:
        return None
    try:
        d = Decimal(s)
    except InvalidOperation:
        return None
    if d == Decimal("0"):
        return None
    return d


def compute_ranks(records: list[dict], separate_reference: bool = True):
    def sort_key(rec):
        ref_penalty = 1 if (separate_reference and rec["is_reference"]) else 0
        return (ref_penalty, -rec["total_score"], rec["player_code"])

    ordered = sorted(records, key=sort_key)
    prev_key = None
    current_rank = 0
    for idx, rec in enumerate(ordered, start=1):
        ref_group = rec["is_reference"] if separate_reference else False
        key = (ref_group, rec["total_score"])
        if key != prev_key:
            current_rank = idx
            prev_key = key
        rec["rank"] = current_rank
        rec["SK"] = f"PLAYER#{rec['rank']:04d}#{rec['player_code']}"
    return ordered


def lambda_handler(event, context):
    season_id = os.environ.get("SEASON_ID", "2026H2")
    cols_env = os.environ.get("TARGET_COLS")
    target_cols = [int(x) for x in cols_env.split(",")] if cols_env else TARGET_COLS

    imported_count = 0
    for record in event.get("Records", []):
        bucket = record["s3"]["bucket"]["name"]
        key = record["s3"]["object"]["key"]
        raw = s3.get_object(Bucket=bucket, Key=key)["Body"].read()

        try:
            text = raw.decode("utf-8-sig")
        except UnicodeDecodeError:
            text = raw.decode("cp932")

        rows = list(csv.reader(io.StringIO(text)))
        now = datetime.now(timezone.utc).isoformat()
        records = []

        for row in rows[8:]:
            if len(row) <= max(target_cols):
                continue
            name = (row[0] or "").strip()
            if not name or name.startswith("■") or "優勝者" in name:
                continue

            scores = [
                v for col in target_cols
                if (v := parse_participation_score(row[col])) is not None
            ]
            games_played = len(scores)
            total_score = sum(scores, Decimal("0"))
            avg_score = (
                (total_score / Decimal(games_played)).quantize(
                    Decimal("0.1"), rounding=ROUND_HALF_UP
                )
                if games_played > 0
                else Decimal("0.0")
            )

            csv_total_raw = parse_participation_score(row[1]) if len(row) > 1 else None
            item = {
                "PK": f"SEASON#{season_id}",
                "SK": "",
                "season_id": season_id,
                "player_code": name,
                "rank": 9999,
                "is_reference": games_played < 3,
                "total_score": total_score,
                "avg_score": avg_score,
                "games_played": games_played,
                "csv_total_audit": csv_total_raw,
                "yakuman": (row[50] or "").strip() if len(row) > 50 and (row[50] or "").strip() not in MISSING_TOKENS else None,
                "source_file": key,
                "updated_at": now,
            }
            records.append({k: v for k, v in item.items() if v is not None})

        ranked = compute_ranks(records, separate_reference=True)

        existing = table.query(
            KeyConditionExpression="PK = :pk AND begins_with(SK, :prefix)",
            ExpressionAttributeValues={":pk": f"SEASON#{season_id}", ":prefix": "PLAYER#"},
            ProjectionExpression="PK, SK",
        )
        with table.batch_writer() as batch:
            for old in existing.get("Items", []):
                batch.delete_item(Key={"PK": old["PK"], "SK": old["SK"]})
            for item in ranked:
                batch.put_item(Item=item)

        table.put_item(Item={
            "PK": f"SEASON#{season_id}",
            "SK": "META#LATEST",
            "season_id": season_id,
            "player_count": len(ranked),
            "target_cols": target_cols,
            "source_file": key,
            "updated_at": now,
        })
        imported_count = len(ranked)

    return {"statusCode": 200, "body": json.dumps({"imported": imported_count})}
