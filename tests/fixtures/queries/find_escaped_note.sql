SELECT id, note FROM integration_items
WHERE note LIKE :pattern ESCAPE '~'
ORDER BY id;
