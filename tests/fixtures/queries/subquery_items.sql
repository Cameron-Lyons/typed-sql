SELECT i.id, i.title,
  (SELECT COUNT(*) FROM integration_metrics m WHERE m.item_id = i.id) AS metric_count
FROM integration_items i
WHERE i.id IN (SELECT item_id FROM integration_metrics WHERE item_id IS NOT NULL)
  AND EXISTS (SELECT 1 FROM integration_categories c WHERE c.id = i.category_id)
ORDER BY i.id ASC;
