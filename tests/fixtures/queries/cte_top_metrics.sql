WITH high_metrics (mid, iid, mscore) AS (
  SELECT id, item_id, score FROM integration_metrics WHERE score >= :min_score
)
SELECT h.mid, i.title, h.mscore
FROM high_metrics h
INNER JOIN integration_items i ON i.id = h.iid
ORDER BY h.mscore DESC;
