USE agent;
-- 给 kamitest 造一个 30 天有效 token 用于验证
UPDATE users SET token='go_verify_token_20261208_test1234567890ab', token_expire=DATE_ADD(NOW(), INTERVAL 30 DAY) WHERE username='kamitest';
SELECT token FROM users WHERE username='kamitest';