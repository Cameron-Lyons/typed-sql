INSERT INTO integration_categories (id, label)
VALUES (:id, :label)
ON CONFLICT (id) DO NOTHING
RETURNING id, label;
