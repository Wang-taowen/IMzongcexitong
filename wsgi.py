"""部署入口：gunicorn wsgi:app（单 worker 多线程，会话保存在进程内存）。

账号与 04_部署账号.sql 一一对应（虚构演示口径）。数据库连接参数沿用
SA_MYSQL_HOST / SA_MYSQL_PORT 环境变量；多 worker 部署需先改造会话存储。
"""
from app import create_app

DEMO_ACCOUNTS = {
    "student": ("sa_demo_s001", "Demo#2026-s001"),
    "initial": ("sa_demo_initial1", "Demo#2026-initial1"),
    "counselor": ("sa_demo_counselor", "Demo#2026-counselor"),
    "final": ("sa_demo_final", "Demo#2026-final"),
    "publisher": ("sa_demo_publisher", "Demo#2026-publisher"),
    "analyst": ("sa_demo_analyst", "Demo#2026-analyst"),
}

app = create_app({"DEMO_ACCOUNTS": DEMO_ACCOUNTS})