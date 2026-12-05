SELECT i.id, i.title, c.label AS category, m.score, m.measured_on, m.meta
FROM integration_items i
INNER JOIN integration_categories c ON c.id = i.category_id
LEFT JOIN integration_metrics m ON m.item_id = i.id
ORDER BY i.id ASC;
