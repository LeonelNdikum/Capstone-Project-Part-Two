import os
import hmac
import uuid
from datetime import datetime, timezone

import pymysql
from pymysql.cursors import DictCursor
from flask import Flask, jsonify, request

app = Flask(__name__)
DB_HOST = os.getenv("DB_HOST", "mysql")
DB_PORT = int(os.getenv("DB_PORT", "3306"))
DB_NAME = os.getenv("DB_NAME", "transport")
DB_USER = os.getenv("DB_USER", "transport")
DB_PASSWORD = os.getenv("DB_PASSWORD", "transport-local-password")
ENQUIRIES_READ_TOKEN = os.getenv("ENQUIRIES_READ_TOKEN", "")

def get_connection():
    return pymysql.connect(host=DB_HOST, port=DB_PORT, user=DB_USER,
                           password=DB_PASSWORD, database=DB_NAME,
                           cursorclass=DictCursor, autocommit=True,
                           connect_timeout=5)


def initialize_database():
    connection = pymysql.connect(host=DB_HOST, port=DB_PORT, user=DB_USER,
                                 password=DB_PASSWORD, database=DB_NAME,
                                 connect_timeout=5, autocommit=True)
    try:
        with connection.cursor() as cursor:
            cursor.execute("""CREATE TABLE IF NOT EXISTS enquiries (
                id VARCHAR(36) PRIMARY KEY,
                name VARCHAR(255) NOT NULL,
                email VARCHAR(255) NOT NULL,
                kind VARCHAR(255) NOT NULL,
                details VARCHAR(2000) NOT NULL,
                created_at VARCHAR(40) NOT NULL
            )""")
    finally:
        connection.close()


if os.getenv("INITIALIZE_DATABASE", "true").lower() == "true":
    import time
    for attempt in range(30):
        try:
            initialize_database()
            break
        except pymysql.MySQLError:
            if attempt == 29:
                raise
            time.sleep(2)


@app.get("/health")
def health():
    return {"status": "ok"}


@app.get("/api/enquiries")
def list_enquiries():
    supplied_token = request.headers.get("Authorization", "").removeprefix("Bearer ")
    if not ENQUIRIES_READ_TOKEN:
        return jsonify(error="Enquiry retrieval is not configured."), 503
    if not hmac.compare_digest(supplied_token, ENQUIRIES_READ_TOKEN):
        return jsonify(error="Unauthorized."), 401
    with get_connection() as connection:
        with connection.cursor() as cursor:
            cursor.execute("SELECT id, name, email, kind, details, created_at FROM enquiries ORDER BY created_at DESC")
            enquiries = cursor.fetchall()
    return jsonify(enquiries=enquiries)


@app.post("/api/enquiries")
def create_enquiry():
    payload = request.get_json(silent=True) or {}
    fields = {key: str(payload.get(key, "")).strip() for key in ("name", "email", "kind", "details")}
    if not all(fields.values()) or len(fields["details"]) > 2000:
        return jsonify(error="Please complete all fields (message limit: 2,000 characters)."), 400
    enquiry = {
        **fields,
        "id": str(uuid.uuid4()),
        "created_at": datetime.now(timezone.utc).isoformat(),
    }
    with get_connection() as connection:
        with connection.cursor() as cursor:
            cursor.execute("INSERT INTO enquiries (id, name, email, kind, details, created_at) VALUES (%s, %s, %s, %s, %s, %s)",
                           (enquiry["id"], fields["name"], fields["email"], fields["kind"], fields["details"], enquiry["created_at"]))
    return jsonify(message="Thanks, your enquiry has been received.", **enquiry), 201


if __name__ == "__main__":
    app.run(host="0.0.0.0", port=5000)
