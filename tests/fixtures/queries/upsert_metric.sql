INSERT INTO integration_metrics (id, item_id, score, payload, measured_on, recorded_at, synced_at, amount, meta)
VALUES (:id, :item_id, :score, :payload, :measured_on, :recorded_at, :synced_at, :amount, :meta)
ON CONFLICT (id) DO UPDATE SET
  score = integration_metrics.score + excluded.score,
  payload = COALESCE(excluded.payload, payload),
  amount = excluded.amount,
  meta = excluded.meta
RETURNING *;
