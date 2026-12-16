-- v20：角色合并——统计分析员视图并入学生视角；公示管理员职责并入院系终审。
-- 底层角色与过程授权不变：终审账号加授 sa_publisher 角色；统计三视图加授 sa_student。
-- 可在已有库上重复执行，不删除业务数据与账号。
USE student_assessment;

GRANT SELECT ON student_assessment.published_results TO 'sa_student';
GRANT SELECT ON student_assessment.class_result_distribution TO 'sa_student';
GRANT SELECT ON student_assessment.project_submission_statistics TO 'sa_student';

DELIMITER $$
DROP PROCEDURE IF EXISTS sa_migrate_v20$$
CREATE PROCEDURE sa_migrate_v20()
BEGIN
    DECLARE done INT DEFAULT 0;
    DECLARE v_login VARCHAR(64);
    DECLARE cur CURSOR FOR
        SELECT login_name FROM reviewer WHERE review_role = 'final' AND login_name IS NOT NULL;
    DECLARE CONTINUE HANDLER FOR NOT FOUND SET done = 1;
    OPEN cur;
    grant_loop: LOOP
        FETCH cur INTO v_login;
        IF done THEN LEAVE grant_loop; END IF;
        SET v_login = REPLACE(v_login, '''', '''''');
        IF EXISTS (SELECT 1 FROM mysql.user WHERE user = REPLACE(v_login, '''''', '''') AND host = 'localhost') THEN
            SET @sql = CONCAT('GRANT ''sa_publisher'' TO ''', v_login, '''@''localhost''');
            PREPARE s FROM @sql; EXECUTE s; DEALLOCATE PREPARE s;
            SET @sql = CONCAT('SET DEFAULT ROLE ''sa_reviewer'', ''sa_publisher'' TO ''', v_login, '''@''localhost''');
            PREPARE s FROM @sql; EXECUTE s; DEALLOCATE PREPARE s;
        END IF;
        IF EXISTS (SELECT 1 FROM mysql.user WHERE user = REPLACE(v_login, '''''', '''') AND host = '127.0.0.1') THEN
            SET @sql = CONCAT('GRANT ''sa_publisher'' TO ''', v_login, '''@''127.0.0.1''');
            PREPARE s FROM @sql; EXECUTE s; DEALLOCATE PREPARE s;
            SET @sql = CONCAT('SET DEFAULT ROLE ''sa_reviewer'', ''sa_publisher'' TO ''', v_login, '''@''127.0.0.1''');
            PREPARE s FROM @sql; EXECUTE s; DEALLOCATE PREPARE s;
        END IF;
    END LOOP;
    CLOSE cur;
END$$
DELIMITER ;
CALL sa_migrate_v20();
DROP PROCEDURE sa_migrate_v20;