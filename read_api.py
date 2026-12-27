import json
import os
from decimal import Decimal
import boto3
from boto3.dynamodb.conditions import Key

dynamodb = boto3.resource("dynamodb")
table = dynamodb.Table(os.environ["TABLE_NAME"])


def to_json_safe(obj):
    if isinstance(obj, Decimal):
        return float(obj)
    if isinstance(obj, dict):
        return {k: to_json_safe(v) for k, v in obj.items()}
    if isinstance(obj, list):
        return [to_json_safe(v) for v in obj]
    return obj


def lambda_handler(event, context):
    path_params = event.get("pathParameters") or {}
    season_id = path_params.get("season_id", "2026H2")

    resp = table.query(KeyConditionExpression=Key("PK").eq(f"SEASON#{season_id}"))
    items = resp.get("Items", [])

    meta = next((i for i in items if i["SK"] == "META#LATEST"), None)
    players = [i for i in items if i["SK"].startswith("PLAYER#")]
    players.sort(key=lambda x: (int(x.get("rank", 9999)), x.get("player_code", "")))

    return {
        "statusCode": 200,
        "headers": {
            "Content-Type": "application/json; charset=utf-8",
            "Access-Control-Allow-Origin": "*",
        },
        "body": json.dumps(to_json_safe({
            "season_id": season_id,
            "meta": meta,
            "players": players,
        }), ensure_ascii=False),
    }
