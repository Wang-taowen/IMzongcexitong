"""部署入口：gunicorn wsgi:app（单 worker 多线程，会话保存在进程内存）。

真实账号口径：学生自助注册（学号即登录名），教职工由管理员在网页创建；
账号管理连接使用 SA_ADMIN_MYSQL_USER / SA_ADMIN_MYSQL_PASSWORD（sa_web_admin）。
多 worker 部署需先改造会话存储。
"""
from app import create_app

app = create_app()