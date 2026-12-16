-- 真实环境基础数据：只含结构目录（班级 / 规则版本 / 加分项目 / 开放学年），
-- 不含任何学生、审核人、申报、成绩或公示数据。在 01 之后、03 之前执行一次。
-- 学生账号由学生网页自助注册；教职工账号由管理员网页创建（见 06_管理账号.sql）。
USE student_assessment;
SET SESSION TRANSACTION ISOLATION LEVEL READ COMMITTED;

INSERT INTO class_group VALUES ('IM01','信息管理一班'), ('IM02','信息管理二班');

INSERT INTO assessment_rule
    (rule_id, rule_name, version_no, cohort, b1_formula, excellent_ratio, a_cap, b1_cap, formula_note, effective_on)
VALUES
    (1,'信息管理系学生素质综合测评（24级及以前）','2026.1','le2024','gpa_x20',0.20,20,80,
     'S=A+B1+B2+C；B1=测评学年课程平均绩点×20；优秀不超过年级20%','2026-05-29'),
    (2,'信息管理系学生素质综合测评（25级及以后）','2026.1','ge2025','weighted_x08',0.20,20,80,
     'S=A+B1+B2+C；B1=测评学年课程加权平均分×0.8；优秀不超过年级20%','2026-05-29');

-- component 与 category 均为 VIRTUAL 生成列（由 rule_key 派生）：只写 rule_key。
INSERT INTO assessment_project
    (project_id, rule_id, rule_key, project_name, score_cap, total_cap, max_items, evidence_required, evidence_requirement)
VALUES
    (101,1,'paper','学术论文',6,NULL,NULL,TRUE,'论文全文或录用证明'),
    (102,1,'book','学术著作',10,NULL,NULL,TRUE,'著作封面/出版证明'),
    (103,1,'project','科研课题',3,NULL,NULL,TRUE,'立项/结项证明'),
    (104,1,'competition','学术竞赛',3.5,NULL,2,TRUE,'获奖证书'),
    (105,1,'ip','知识产权',2,NULL,2,TRUE,'授权证书'),
    (111,1,'social_work','社会工作',4,NULL,1,TRUE,'任职证明'),
    (112,1,'volunteer','志愿服务',1,NULL,1,TRUE,'志愿时长证明'),
    (113,1,'practice','实践活动',1,NULL,7,TRUE,'获奖/参与证明'),
    (201,2,'paper','学术论文',6,NULL,NULL,TRUE,'论文全文或录用证明'),
    (202,2,'book','学术著作',10,NULL,NULL,TRUE,'著作封面/出版证明'),
    (203,2,'project','科研课题',3,NULL,NULL,TRUE,'立项/结项证明'),
    (204,2,'competition','学术竞赛',3.5,NULL,2,TRUE,'获奖证书'),
    (205,2,'ip','知识产权',2,NULL,2,TRUE,'授权证书'),
    (211,2,'social_work','社会工作',4,NULL,1,TRUE,'任职证明'),
    (212,2,'volunteer','志愿服务',1,NULL,1,TRUE,'志愿时长证明'),
    (213,2,'practice','实践活动',1,NULL,7,TRUE,'获奖/参与证明');

-- 当前开放学年：申报窗口自部署起 60 天，公示管理员可提前截止。
INSERT INTO academic_year(year_id, year_name, starts_on, ends_on, opens_at, deadline_at, status) VALUES
    ('2026-2027','2026–2027 学年','2026-09-01','2027-08-31',
     UTC_TIMESTAMP() - INTERVAL 1 DAY, UTC_TIMESTAMP() + INTERVAL 60 DAY,'open');