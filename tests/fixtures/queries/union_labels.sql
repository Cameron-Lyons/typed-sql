SELECT id, label AS name FROM integration_categories
UNION ALL
SELECT id, title FROM integration_items
ORDER BY id DESC
LIMIT :lim;
