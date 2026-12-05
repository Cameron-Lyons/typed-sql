SELECT i.category_id, COUNT(*) AS item_count, COUNT(DISTINCT i.stock) AS distinct_stocks,
  SUM(i.stock) AS total_stock, AVG(i.stock) AS avg_stock,
  MIN(i.stock) AS min_stock, MAX(i.stock) AS max_stock
FROM integration_items i
GROUP BY i.category_id
HAVING COUNT(*) >= :min_items
ORDER BY total_stock DESC;
