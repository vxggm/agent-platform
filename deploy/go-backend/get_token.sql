USE agent;
SELECT token FROM users WHERE status=0 AND token != '' LIMIT 1;