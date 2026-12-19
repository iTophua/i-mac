#!/usr/bin/env python3
"""生成一次发布的 appcast.xml（Sparkle 更新源）和版本说明。

用法：
  make_appcast.py --tag v0.1.0 --archive dist/iMac-0.1.0.zip \\
                  --signature-line "$(sign_update … 的输出)" \\
                  --info-plist dist/iMac.app/Contents/Info.plist --out-dir dist

版本说明的来源：tag 带注释正文就用它；否则列出上一个 tag 到这个 tag 之间的提交标题
  （fix(launcher): … → 「修复 · 启动台」+ 标题），并链接到 Release 页看完整记录。
appcast 里只有这一个版本：feed 地址指向「最新 Release」的 appcast.xml，旧的用不上。
"""

import argparse
import datetime
import html
import plistlib
import re
import subprocess
import sys
from pathlib import Path

# 提交标题里的 scope → 页面上的名字（没列的 scope 原样显示）
SCOPE_LABELS = {
    "launcher": "启动台", "clipboard": "剪贴板", "screenshot": "截图", "translate": "翻译",
    "terminal": "终端", "clean": "系统维护", "systemcare": "系统维护", "monitor": "监控",
    "notch": "灵动岛", "theme": "主题", "plugins": "插件", "settings": "设置", "menu": "菜单栏",
}
TYPE_LABELS = {
    "feat": "新增", "fix": "修复", "refactor": "重构", "perf": "性能", "docs": "文档",
    "build": "构建", "ci": "构建", "chore": "杂项", "style": "样式", "test": "测试",
}
MAX_COMMITS = 60
SUBJECT_PATTERN = re.compile(r"^(?P<type>[a-z]+)(?:\((?P<scope>[^)]*)\))?!?:\s*(?P<title>.*)$")


def git(*args: str) -> str:
    return subprocess.run(["git", *args], capture_output=True, text=True, check=True).stdout.strip()


def try_git(*args: str) -> str | None:
    try:
        return git(*args)
    except subprocess.CalledProcessError:
        return None


def previous_tag(tag: str) -> str | None:
    """上一个 vX.Y.Z tag（只看能从这个 tag 追溯到的）"""
    return try_git("describe", "--tags", "--match", "v[0-9]*", "--abbrev=0", f"{tag}^")


def format_subject(subject: str) -> str:
    """fix(launcher): 应用索引… → 「修复 · 启动台」应用索引…；不是这个格式的原样显示"""
    match = SUBJECT_PATTERN.match(subject)
    if not match:
        return html.escape(subject)
    kind = TYPE_LABELS.get(match["type"], match["type"])
    scope = match["scope"]
    label = SCOPE_LABELS.get(scope, scope)
    head = f"{kind} · {label}" if label else kind
    return f"<strong>[{html.escape(head)}]</strong> {html.escape(match['title'])}"


def annotated_body(tag: str) -> str:
    """tag 的注释正文（第一行之后的部分）；轻量 tag 或只有标题的返回空"""
    body = try_git("tag", "-l", "--format=%(contents:body)", tag) or ""
    return body.strip()


def notes_html(tag: str, repo: str, previous: str | None) -> str:
    body = annotated_body(tag)
    if body:
        paragraphs = "".join(f"<p>{html.escape(line)}</p>" for line in body.splitlines() if line.strip())
        return paragraphs

    if previous:
        subjects = git("log", "--no-merges", "--format=%s", f"{previous}..{tag}").splitlines()
    else:
        subjects = git("log", "--no-merges", "--format=%s", tag).splitlines()
    subjects = [s for s in subjects if s.strip()]
    if not subjects:
        return "<p>维护性更新。</p>"
    shown, rest = subjects[:MAX_COMMITS], subjects[MAX_COMMITS:]
    items = "".join(f"<li>{format_subject(s)}</li>" for s in shown)
    more = ""
    if rest:
        compare = f"https://github.com/{repo}/compare/{previous}...{tag}" if previous else f"https://github.com/{repo}/releases/tag/{tag}"
        more = f'<p>…另有 {len(rest)} 次提交，<a href="{compare}">看完整记录</a>。</p>'
    return f"<ul>{items}</ul>{more}"


def cdata(text: str) -> str:
    """CDATA 里不能出现 ]]>，拆成两段绕开"""
    return text.replace("]]>", "]]]]><![CDATA[>")


def parse_signature_line(line: str) -> tuple[str, int]:
    signature = re.search(r'sparkle:edSignature="([^"]+)"', line)
    length = re.search(r'length="(\d+)"', line)
    if not signature or not length:
        sys.exit(f"认不出 sign_update 的输出：{line!r}")
    return signature.group(1), int(length.group(1))


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--tag", required=True, help="vX.Y.Z")
    parser.add_argument("--archive", required=True, help="更新包 zip")
    parser.add_argument("--signature-line", required=True, help="sign_update 的输出行")
    parser.add_argument("--info-plist", required=True, help="打进 zip 的那份 iMac.app 的 Info.plist")
    parser.add_argument("--out-dir", required=True)
    parser.add_argument("--repo", default="iTophua/i-mac", help="GitHub 仓库 owner/name")
    parser.add_argument("--download-base", default=None, help="下载地址前缀，默认 GitHub Release 的 download/<tag>/")
    args = parser.parse_args()

    tag = args.tag.lstrip("v")
    archive = Path(args.archive)
    if not archive.is_file():
        sys.exit(f"找不到更新包：{archive}")
    signature, length = parse_signature_line(args.signature_line)
    if archive.stat().st_size != length:
        sys.exit(f"appcast 里的 length 和文件大小不一致：{archive.stat().st_size} vs {length}")

    with open(args.info_plist, "rb") as handle:
        info = plistlib.load(handle)
    version = info["CFBundleShortVersionString"]
    build = info["CFBundleVersion"]
    minimum = info.get("LSMinimumSystemVersion", "")
    if version != tag:
        sys.exit(f"tag 是 {args.tag}，但产物的版本是 {version}")

    previous = previous_tag(args.tag)
    release_url = f"https://github.com/{args.repo}/releases/tag/v{tag}"
    download_base = args.download_base or f"https://github.com/{args.repo}/releases/download/v{tag}"
    published = datetime.datetime.now(datetime.timezone.utc).strftime("%a, %d %b %Y %H:%M:%S +0000")

    notes = notes_html(f"v{tag}", args.repo, previous)
    appcast = f"""<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>iMac</title>
    <link>https://github.com/{args.repo}</link>
    <description>iMac 的更新源</description>
    <item>
      <title>iMac {version}</title>
      <link>{release_url}</link>
      <pubDate>{published}</pubDate>
      <sparkle:version>{build}</sparkle:version>
      <sparkle:shortVersionString>{version}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>{minimum}</sparkle:minimumSystemVersion>
      <sparkle:fullReleaseNotesLink>{release_url}</sparkle:fullReleaseNotesLink>
      <description><![CDATA[{cdata(notes)}]]></description>
      <enclosure url="{download_base}/{archive.name}" length="{length}" type="application/octet-stream" sparkle:edSignature="{signature}"/>
    </item>
  </channel>
</rss>
"""
    out = Path(args.out_dir)
    out.mkdir(parents=True, exist_ok=True)
    (out / "appcast.xml").write_text(appcast, encoding="utf-8")
    (out / f"release-notes-{version}.html").write_text(notes, encoding="utf-8")
    print(f"appcast: {out / 'appcast.xml'}（iMac {version}，构建 {build}，最低 macOS {minimum}，{length} 字节）")
    print(f"notes:   {out / f'release-notes-{version}.html'}")


if __name__ == "__main__":
    main()
