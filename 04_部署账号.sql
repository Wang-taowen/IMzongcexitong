-- v15 R6：部署账号创建脚本（评审意见：过程依赖 SUBSTRING_INDEX(USER(),'@',1) 的登录身份，
-- 账号创建语句必须完整给出，保证部署可复现）。
-- 在 01/02/03 之后、用管理员账号执行一次。全部账号与密码均为虚构演示口径；
-- 正式部署请逐条替换密码，并按需把 'localhost' 改为应用服务器来源主机。
-- 网页后端（wsgi.py）的 DEMO_ACCOUNTS 与本文件账号/密码一一对应。
USE student_assessment;

-- 学生账号：login_name 已在 02_演示数据.sql 写入 student 表（sa_demo_s001…s010）。
-- 这里给出全部 10 名学生的账号；网页一键演示只使用 s001。
CREATE USER IF NOT EXISTS 'sa_demo_s001'@'localhost' IDENTIFIED BY 'Demo#2026-s001';
CREATE USER IF NOT EXISTS 'sa_demo_s002'@'localhost' IDENTIFIED BY 'Demo#2026-s002';
CREATE USER IF NOT EXISTS 'sa_demo_s003'@'localhost' IDENTIFIED BY 'Demo#2026-s003';
CREATE USER IF NOT EXISTS 'sa_demo_s004'@'localhost' IDENTIFIED BY 'Demo#2026-s004';
CREATE USER IF NOT EXISTS 'sa_demo_s005'@'localhost' IDENTIFIED BY 'Demo#2026-s005';
CREATE USER IF NOT EXISTS 'sa_demo_s006'@'localhost' IDENTIFIED BY 'Demo#2026-s006';
CREATE USER IF NOT EXISTS 'sa_demo_s007'@'localhost' IDENTIFIED BY 'Demo#2026-s007';
CREATE USER IF NOT EXISTS 'sa_demo_s008'@'localhost' IDENTIFIED BY 'Demo#2026-s008';
CREATE USER IF NOT EXISTS 'sa_demo_s009'@'localhost' IDENTIFIED BY 'Demo#2026-s009';
CREATE USER IF NOT EXISTS 'sa_demo_s010'@'localhost' IDENTIFIED BY 'Demo#2026-s010';
GRANT 'sa_student' TO
    'sa_demo_s001'@'localhost', 'sa_demo_s002'@'localhost', 'sa_demo_s003'@'localhost',
    'sa_demo_s004'@'localhost', 'sa_demo_s005'@'localhost', 'sa_demo_s006'@'localhost',
    'sa_demo_s007'@'localhost', 'sa_demo_s008'@'localhost', 'sa_demo_s009'@'localhost',
    'sa_demo_s010'@'localhost';
SET DEFAULT ROLE 'sa_student' TO
    'sa_demo_s001'@'localhost', 'sa_demo_s002'@'localhost', 'sa_demo_s003'@'localhost',
    'sa_demo_s004'@'localhost', 'sa_demo_s005'@'localhost', 'sa_demo_s006'@'localhost',
    'sa_demo_s007'@'localhost', 'sa_demo_s008'@'localhost', 'sa_demo_s009'@'localhost',
    'sa_demo_s010'@'localhost';

-- 审核账号：login_name 已在 02 写入 reviewer 表（初审按班级绑定）。
CREATE USER IF NOT EXISTS 'sa_demo_initial1'@'localhost' IDENTIFIED BY 'Demo#2026-initial1';
CREATE USER IF NOT EXISTS 'sa_demo_initial2'@'localhost' IDENTIFIED BY 'Demo#2026-initial2';
CREATE USER IF NOT EXISTS 'sa_demo_counselor'@'localhost' IDENTIFIED BY 'Demo#2026-counselor';
CREATE USER IF NOT EXISTS 'sa_demo_final'@'localhost' IDENTIFIED BY 'Demo#2026-final';
GRANT 'sa_reviewer' TO
    'sa_demo_initial1'@'localhost', 'sa_demo_initial2'@'localhost',
    'sa_demo_counselor'@'localhost', 'sa_demo_final'@'localhost';
SET DEFAULT ROLE 'sa_reviewer' TO
    'sa_demo_initial1'@'localhost', 'sa_demo_initial2'@'localhost',
    'sa_demo_counselor'@'localhost', 'sa_demo_final'@'localhost';

-- 公示管理员与统计分析员：按角色识别，无需业务表绑定。
CREATE USER IF NOT EXISTS 'sa_demo_publisher'@'localhost' IDENTIFIED BY 'Demo#2026-publisher';
GRANT 'sa_publisher' TO 'sa_demo_publisher'@'localhost';
SET DEFAULT ROLE 'sa_publisher' TO 'sa_demo_publisher'@'localhost';
CREATE USER IF NOT EXISTS 'sa_demo_analyst'@'localhost' IDENTIFIED BY 'Demo#2026-analyst';
GRANT 'sa_analyst' TO 'sa_demo_analyst'@'localhost';
SET DEFAULT ROLE 'sa_analyst' TO 'sa_demo_analyst'@'localhost';

-- 管理员：仅供 SQL 客户端直连维护（web_profile 无管理员绑定，不出现在网页演示列表）。
CREATE USER IF NOT EXISTS 'sa_demo_admin'@'localhost' IDENTIFIED BY 'Demo#2026-admin';
GRANT 'sa_admin' TO 'sa_demo_admin'@'localhost';
SET DEFAULT ROLE 'sa_admin' TO 'sa_demo_admin'@'localhost';