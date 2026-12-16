"""网页集成测试：真实口径 A/B1/B2/C、基础分录入、三级审核、公示与重启持久。"""
from io import BytesIO
import json
import os
from pathlib import Path
import re
import tempfile
import unittest

from app import create_app
from demo import demo_database
from mysql import connector


def csrf(client):
    with client.session_transaction() as session:
        return session["csrf"]


def post(client, path, data=None):
    return client.post(path, data={"csrf": csrf(client), **(data or {})}, follow_redirects=True)


def login(app, actor=None, credentials=None):
    client = app.test_client()
    client.get("/login")
    result = post(client, "/login", {"demo_actor": actor} if actor else credentials)
    if result.request.path == "/login":
        raise AssertionError(result.get_data(as_text=True))
    return client


class AssessmentWorkflow(unittest.TestCase):
    def test_full_workflow(self):
        parent = os.getenv("SA_TEST_DIR")
        with tempfile.TemporaryDirectory(prefix="sa-test-", dir=parent) as directory:
            with demo_database(directory) as config:
                app = create_app({**config, "TESTING": True})
                self.exercise(app, Path(directory), config)

            with demo_database(directory) as config:
                student = login(create_app(config), "student")
                result = student.get("/student/results?year=2026-2027")
                self.assertIn("106.90", result.get_data(as_text=True))

    def exercise(self, app, directory, config):
        year = "2026-2027"
        student = login(app, "student")
        initial = login(app, "initial")
        counselor = login(app, "counselor")
        final = login(app, "final")
        secrets = json.loads((directory / "local-state.json").read_text())["passwords"]
        initial_other = login(app, credentials={
            "username": "sa_demo_initial2", "password": secrets["initial_other"]})

        def text(response):
            self.assertEqual(response.status_code, 200)
            return response.get_data(as_text=True)

        # 基础分：两个班的班级工作组分别录入 A/B1。
        result = post(initial, "/review/base", {
            "year": year, "a_S001": "18", "b1_S001": "3.9",
            "a_S002": "17", "b1_S002": "3.2", "a_S005": "17", "b1_S005": "3.3",
        })
        self.assertIn("已保存", text(result))
        result = post(initial_other, "/review/base", {
            "year": year, "a_S003": "16", "b1_S003": "3.0", "a_S004": "16", "b1_S004": "3.1",
        })
        self.assertIn("已保存", text(result))

        self.assertIn("98.90", text(student.get("/student/results?year=2025-2026")))
        self.assertIn("优秀", text(student.get("/student/results?year=2025-2026")))
        self.assertIn("基础分录入", text(initial.get("/review/base")))

        self.assertIn("已保存填报表", text(post(student, "/student/action/form", {"year": year, "notes": "真实口径填报"})))

        def save(project, detail, score, paper_title=None, is_corresponding=None):
            data = {
                "year": year, "project_id": project, "claimed_score": score,
                "details": detail, "occurred_on": "2026-10-10",
            }
            if paper_title is not None:
                data["paper_title"] = paper_title
                data["is_corresponding"] = "1" if is_corresponding else "0"
            response = post(student, "/student/action/item", data)
            self.assertIn("条目已保存", text(response))
            return int(re.search(r"[?&]edit=(\d+)", response.request.url)[1])

        paper = save(101, "JCR 一区论文，第一作者", "2.4",
                     paper_title="信息计量学前沿综述", is_corresponding=False)
        book = save(102, "学术专著，第一作者", "5")
        project = save(103, "独立完成校级课题", "3")
        for item, name in ((paper, "论文证明.txt"), (book, "著作证明.txt"), (project, "课题证明.txt")):
            self.assertIn("已上传 1 份证明材料", text(post(student, "/student/action/upload", {
                "year": year, "item_id": item, "evidence": (BytesIO(b"proof-" + name.encode()), name),
            })))
        self.assertIn("已上传 2 份证明材料", text(post(student, "/student/action/upload", {
            "year": year, "item_id": paper,
            "evidence": [(BytesIO(b"proof-a"), "录用通知.txt"), (BytesIO(b"proof-b"), "检索证明.txt")],
        })))
        self.assertIn("提交成功", text(post(student, "/student/action/submit", {"year": year})))
        submitted_page = text(student.get(f"/student?year={year}"))
        for name in ("论文证明.txt", "录用通知.txt", "检索证明.txt"):
            self.assertIn(name, submitted_page)

        queue = text(initial.get(f"/review?year={year}"))
        for item in (paper, book, project):
            self.assertIn(f"/review/{item}", queue)
        for item, score in ((paper, "2.4"), (book, "5"), (project, "3")):
            self.assertIn("审核决定已保存", text(post(initial, f"/review/{item}", {"decision": "pass", "score": score})))
            self.assertIn("审核决定已保存", text(post(final, f"/review/{item}", {"decision": "pass", "score": score})))
        # v19：辅导员人在环外——审批被拒、可提异议；学生可见班级初审给分。
        self.assertIn("监督角色", text(post(counselor, f"/review/{paper}", {"decision": "pass", "score": "2.4"})))
        self.assertIn("监督异议已记录", text(post(counselor, f"/review/{paper}/note", {"note": "演示异议：请复核作者顺序"})))
        self.assertIn("演示异议", text(initial.get(f"/review/{paper}")))
        self.assertIn("班级工作小组初审 +2.40 分", text(student.get(f"/student?year={year}")))

        # v14：公示完整性守卫要求"在册学生要么建档、要么登记豁免"。
        # 本演示只为 S001/S002 建了网页账号，S006-S010 无账号可录分，由管理员登记不参评豁免。
        admin = connector.connect(host=config["MYSQL_HOST"], port=config["MYSQL_PORT"],
                                  user="sa_demo_admin", password=secrets["admin"],
                                  database="student_assessment", autocommit=True,
                                  connection_timeout=5)
        try:
            with admin.cursor() as cur:
                for sid in ("S006", "S007", "S008", "S009", "S010"):
                    cur.callproc("admin_exempt_student", (year, sid, "演示：该年级本年度不参评"))
                    for _ in cur.stored_results():
                        pass
        finally:
            admin.close()

        # v20：公示操作归院系终审；统计视图归学生视角。
        self.assertIn("已结束该学年", text(post(final, "/publication/close", {"year": year, "confirm": "yes"})))
        self.assertIn("结果已公示", text(post(final, "/publication/publish", {"year": year, "confirm": "yes"})))

        page = text(student.get(f"/student/results?year={year}"))
        self.assertIn("106.40", page)
        self.assertIn("优秀", page)
        self.assertIn("年级第 1 名", page)
        self.assertIn("10.40", page)  # B2 = 2.4 + 5 + 3
        self.assertIn("106.40", text(student.get(f"/analytics?year={year}")))
        analytics_baseline = text(student.get(f"/analytics?year={year}")).count("106.40")

        # v23：已公示后院系终审可恢复申报；学生撤回重报、重审、重新公示，结果不重复。
        self.assertIn("恢复申报", text(final.get(f"/publication?year={year}")))
        self.assertIn("顺延天数", text(post(final, "/publication/reopen", {"year": year, "confirm": "yes", "days": "0"})))
        self.assertIn("已恢复申报", text(post(final, "/publication/reopen", {"year": year, "confirm": "yes", "days": "30"})))
        self.assertIn("撤回并修改", text(student.get(f"/student?year={year}")))
        self.assertIn("原表已撤回为草稿", text(post(student, "/student/action/reopen", {"year": year})))
        self.assertIn("提交成功", text(post(student, "/student/action/submit", {"year": year})))
        for item, score in ((paper, "2.4"), (book, "5"), (project, "3")):
            self.assertIn("审核决定已保存", text(post(initial, f"/review/{item}", {"decision": "pass", "score": score})))
            self.assertIn("审核决定已保存", text(post(final, f"/review/{item}", {"decision": "pass", "score": score})))
        self.assertIn("已结束该学年", text(post(final, "/publication/close", {"year": year, "confirm": "yes"})))
        self.assertIn("结果已公示", text(post(final, "/publication/publish", {"year": year, "confirm": "yes"})))
        self.assertIn("106.40", text(student.get(f"/student/results?year={year}")))
        self.assertEqual(text(student.get(f"/analytics?year={year}")).count("106.40"), analytics_baseline)

        # v24：志愿时长单独约束——学生填时长+截图，审核只核对一致性不给分；
        # 公示时按年级排名折算档分入 C。4 人参与 40/30/20/10 → 第 1 名 25% → 0.5 分。
        self.assertIn("已恢复申报", text(post(final, "/publication/reopen", {"year": year, "confirm": "yes", "days": "30"})))
        self.assertIn("原表已撤回为草稿", text(post(student, "/student/action/reopen", {"year": year})))
        result = post(student, "/student/action/item", {
            "year": year, "project_id": "112", "claimed_score": "0",
            "details": "志愿北京本学年总时长 40 小时", "occurred_on": "2026-10-10",
            "volunteer_hours": "40",
        })
        self.assertIn("条目已保存", text(result))
        vol = int(re.search(r"[?&]edit=(\d+)", result.request.url)[1])
        self.assertIn("已上传 1 份证明材料", text(post(student, "/student/action/upload", {
            "year": year, "item_id": vol, "evidence": (BytesIO(b"\x89PNG-fake"), "志愿截图.png"),
        })))
        self.assertIn("提交成功", text(post(student, "/student/action/submit", {"year": year})))
        self.assertIn("不填写分数", text(post(initial, f"/review/{vol}", {"decision": "pass", "score": "1"})))
        for item, score in ((paper, "2.4"), (book, "5"), (project, "3")):
            self.assertIn("审核决定已保存", text(post(initial, f"/review/{item}", {"decision": "pass", "score": score})))
            self.assertIn("审核决定已保存", text(post(final, f"/review/{item}", {"decision": "pass", "score": score})))
        self.assertIn("审核决定已保存", text(post(initial, f"/review/{vol}", {"decision": "pass"})))
        self.assertIn("审核决定已保存", text(post(final, f"/review/{vol}", {"decision": "pass"})))
        # 其余三名有档案学生由管理员补登志愿时长，凑成 4 人排名。
        admin = connector.connect(host=config["MYSQL_HOST"], port=config["MYSQL_PORT"],
                                  user="root",
                                  password=json.loads((directory / "local-state.json").read_text())["root_password"],
                                  database="student_assessment", autocommit=True,
                                  connection_timeout=5)
        try:
            with admin.cursor() as cur:
                for sid, hours in (("S003", 30), ("S004", 20), ("S005", 10)):
                    cur.execute("INSERT INTO application_form(student_id, year_id, status, round_no, submitted_at) "
                                "VALUES (%s,%s,'submitted',1,UTC_TIMESTAMP(6))", (sid, year))
                    form_id = cur.lastrowid
                    cur.execute("INSERT INTO application_item(form_id, project_id, details, claimed_score, "
                                "occurred_on, status, volunteer_hours) "
                                "VALUES (%s,112,'志愿北京时长',0,'2026-10-10','approved',%s)", (form_id, hours))
        finally:
            admin.close()
        self.assertIn("已结束该学年", text(post(final, "/publication/close", {"year": year, "confirm": "yes"})))
        self.assertIn("结果已公示", text(post(final, "/publication/publish", {"year": year, "confirm": "yes"})))
        page = text(student.get(f"/student/results?year={year}"))
        self.assertIn("106.90", page)
        self.assertIn("1 / 4", page)
        self.assertIn("+0.5", page)


if __name__ == "__main__":
    unittest.main()
