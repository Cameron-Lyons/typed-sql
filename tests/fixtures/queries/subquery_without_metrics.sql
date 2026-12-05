SELECT i.id, i.title
FROM integration_items i
WHERE i.id NOT IN (SELECT item_id FROM integration_metrics WHERE item_id IS NOT NULL)
  AND NOT EXISTS (SELECT 1 FROM integration_metrics m WHERE m.item_id = i.id)
  AND i.stock >= (SELECT MIN(stock) FROM integration_items)
ORDER BY i.id ASC;
