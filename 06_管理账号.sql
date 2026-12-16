-- 真实环境管理账号：在 01/05/03 之后执行一次。
-- __WEB_ADMIN_PW__ / __ADMIN_PW__ 由部署脚本替换为随机口令；
-- sa_web_admin 仅供网页后端创建/重置账号使用，admin 为网页初始管理员（登录后请立即改密码）。
USE student_assessment;

CREATE USER IF NOT EXISTS 'sa_web_admin'@'localhost' IDENTIFIED BY '__WEB_ADMIN_PW__';
CREATE USER IF NOT EXISTS 'sa_web_admin'@'127.0.0.1' IDENTIFIED BY '__WEB_ADMIN_PW__';
GRANT CREATE USER ON *.* TO 'sa_web_admin'@'localhost', 'sa_web_admin'@'127.0.0.1';
GRANT 'sa_student', 'sa_reviewer', 'sa_publisher', 'sa_analyst', 'sa_admin'
    TO 'sa_web_admin'@'localhost', 'sa_web_admin'@'127.0.0.1' WITH ADMIN OPTION;
SET DEFAULT ROLE 'sa_admin' TO 'sa_web_admin'@'localhost', 'sa_web_admin'@'127.0.0.1';
GRANT SELECT (user, host) ON mysql.user TO 'sa_web_admin'@'localhost', 'sa_web_admin'@'127.0.0.1';
GRANT SELECT ON mysql.default_roles TO 'sa_web_admin'@'localhost', 'sa_web_admin'@'127.0.0.1';

CREATE USER IF NOT EXISTS 'admin'@'localhost' IDENTIFIED BY '__ADMIN_PW__';
CREATE USER IF NOT EXISTS 'admin'@'127.0.0.1' IDENTIFIED BY '__ADMIN_PW__';
GRANT 'sa_admin' TO 'admin'@'localhost', 'admin'@'127.0.0.1';
SET DEFAULT ROLE 'sa_admin' TO 'admin'@'localhost', 'admin'@'127.0.0.1';