"""Local checkout timelines built from storefront and commerce log records."""

import hmac
import re


JOURNEY_REF = re.compile(r"journey1_[A-Za-z0-9_-]{43}")
REQUEST_ID = re.compile(r"[A-Za-z0-9._-]{1,128}")
LOCAL_CHECKOUT = re.compile(r"[0-9a-f]{64}")
FIELDS = {
    "timestamp_ms": "BIGINT", "journey": "VARCHAR", "request_chain": "VARCHAR",
    "page_route": "VARCHAR", "page_source": "VARCHAR",
    "product": "VARCHAR", "variant": "VARCHAR", "quantity": "BIGINT",
}


def local_ref(key, domain, value, pattern):
    if isinstance(value, str) and pattern.fullmatch(value):
        return hmac.digest(key, (domain + "\0" + value).encode("ascii"), "sha256").hex()
    return None


def trace_fields(key, record, correlation, row):
    """Request-chain identifiers are used during sync and discarded afterward."""
    fields = {
        "journey": local_ref(key, "journey", correlation.get("journeyRef"), JOURNEY_REF),
        "request_chain": local_ref(key, "request", correlation.get("requestId"), REQUEST_ID),
    }
    if row.get("event", "").startswith("commerce.cart."):
        for column, field in (("product", "productName"), ("variant", "variantLabel")):
            label = record.get(field)
            if isinstance(label, str) and 0 < len(label) <= 200 and label.isprintable():
                fields[column] = label
        quantity = record.get("resultingQuantity")
        if type(quantity) is int and 0 <= quantity <= 2**53 - 1:
            fields["quantity"] = quantity
    return fields


def init(db):
    db.execute("""
        CREATE TABLE IF NOT EXISTS checkout_actions (
            environment VARCHAR, event_id VARCHAR, checkout VARCHAR, journey VARCHAR,
            timestamp_ms BIGINT, event VARCHAR, step VARCHAR, outcome VARCHAR, delivery VARCHAR,
            product VARCHAR, variant VARCHAR, quantity BIGINT, PRIMARY KEY (environment, event_id)
        )
    """)
    db.execute("""
        CREATE TABLE IF NOT EXISTS checkout_pages (
            environment VARCHAR, event_id VARCHAR, journey VARCHAR,
            timestamp_ms BIGINT, route VARCHAR, source VARCHAR, PRIMARY KEY (environment, event_id)
        )
    """)


def cache_trace(db, environment):
    db.execute("""
        INSERT INTO checkout_actions
        SELECT ?, commerce.event_id, commerce.checkout,
            CASE WHEN EXISTS (
                SELECT 1 FROM staged_logs AS access
                WHERE access.checkout IS NULL AND access.journey = commerce.journey
                  AND access.request_chain = commerce.request_chain
            ) THEN commerce.journey END,
            commerce.timestamp_ms, commerce.event, commerce.step, commerce.outcome,
            commerce.delivery, commerce.product, commerce.variant, commerce.quantity
        FROM staged_logs AS commerce
        WHERE commerce.checkout IS NOT NULL
        ON CONFLICT (environment, event_id) DO UPDATE SET
            journey = coalesce(excluded.journey, checkout_actions.journey)
    """, [environment])
    db.execute("""
        INSERT INTO checkout_pages
        SELECT ?, page.event_id, page.journey, page.timestamp_ms, page.page_route, page.page_source
        FROM staged_logs AS page
        WHERE page.page_view AND EXISTS (
            SELECT 1 FROM checkout_actions AS action
            WHERE action.environment = ? AND action.journey = page.journey
              AND action.timestamp_ms >= page.timestamp_ms
        )
        ON CONFLICT DO NOTHING
    """, [environment, environment])


def choices(db, environment, start, end):
    return db.execute("""
        SELECT checkout, min(timestamp_ms), count(*) FILTER (WHERE event LIKE 'commerce.cart.%')
        FROM checkout_actions WHERE environment = ? AND timestamp_ms BETWEEN ? AND ?
        GROUP BY checkout ORDER BY max(timestamp_ms) DESC, checkout LIMIT 100
    """, [environment, start, end]).fetchall()


def timeline(db, environment, start, end, checkout):
    db.execute("SET VARIABLE journey_environment = ?", [environment])
    db.execute("SET VARIABLE selected_checkout = ?", [checkout])
    rows = db.execute("""
        WITH actions AS (
            SELECT * FROM checkout_actions
            WHERE environment = getvariable('journey_environment')
        ), selected AS (
            SELECT * FROM actions WHERE checkout = getvariable('selected_checkout')
        ), windows AS (
            SELECT journey, min(timestamp_ms) AS first_action, max(timestamp_ms) AS last_action
            FROM selected WHERE journey IS NOT NULL GROUP BY journey
        ), bounds AS (
            SELECT windows.*,
                (SELECT max(other.timestamp_ms) FROM actions AS other
                 WHERE other.journey = windows.journey AND other.timestamp_ms < windows.first_action
                   AND other.checkout <> getvariable('selected_checkout')) AS previous_checkout,
                (SELECT min(other.timestamp_ms) FROM actions AS other
                 WHERE other.journey = windows.journey AND other.timestamp_ms >= windows.first_action
                   AND other.checkout <> getvariable('selected_checkout')) AS next_checkout
            FROM windows
        )
        SELECT timestamp_ms, route, source, NULL AS event, NULL AS step, NULL AS outcome,
            NULL AS delivery, NULL AS product, NULL AS variant, NULL AS quantity, event_id
        FROM checkout_pages AS page JOIN bounds USING (journey)
        WHERE page.environment = getvariable('journey_environment')
          AND timestamp_ms BETWEEN ? AND ? AND timestamp_ms <= last_action
          AND (previous_checkout IS NULL OR timestamp_ms > previous_checkout)
          AND (next_checkout IS NULL OR timestamp_ms < next_checkout)
          AND EXISTS (SELECT 1 FROM selected WHERE timestamp_ms BETWEEN ? AND ?)
        UNION ALL
        SELECT timestamp_ms, NULL, NULL, event, step, outcome, delivery, product, variant,
            quantity, event_id
        FROM selected WHERE timestamp_ms BETWEEN ? AND ?
        ORDER BY timestamp_ms, event NULLS FIRST, event_id
    """, [start, end, start, end, start, end])
    fields = [column[0] for column in rows.description[:-1]]
    return [dict(zip(fields, row[:-1])) for row in rows.fetchall()]
