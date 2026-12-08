import AppKit
import Foundation

/// 新建插件脚手架：设置页「新建插件…」入口。
/// 内嵌默认模板（不依赖插件仓库是否在本地），生成 plugin.json + index.html
enum PluginScaffold {
    struct Options {
        let id: String
        let name: String
        /// 生成到的父目录（通常 = 开发目录，如 i-mac-plugins/plugins）
        let parent: URL
        let keyword: String
    }

    /// 生成插件目录（已存在则抛错），返回新目录
    static func create(_ options: Options) throws -> URL {
        // 标识会成为目录名：先按清单的规则验一遍，再动文件系统
        guard PluginManifest.isSafeID(options.id) else {
            throw ScaffoldError.unsafeID(options.id)
        }
        let dir = options.parent.appendingPathComponent(options.id, isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: options.parent, withIntermediateDirectories: true)
        guard !fm.fileExists(atPath: dir.path) else {
            throw ScaffoldError.alreadyExists(dir.path)
        }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        // 清单用 JSON 序列化生成：名称里的引号 / 反斜杠 / 换行都会被正确转义
        //（手拼字符串时它们会让 plugin.json 变成非法 JSON，新插件加载不出来）
        let manifest: [String: Any] = [
            "id": options.id,
            "name": options.name,
            "version": "0.1.0",
            "description": "\(options.name)（脚手架生成，改我）",
            "author": "",
            "main": "index.html",
            "keywords": [options.keyword],
            // 启动台里入口磁贴的颜色：给一个占位，新插件一出来就带着自己的颜色；改我就是
            "color": "#0EA5E9",
            "apiVersion": 2,
            "window": ["width": 640, "height": 360],
            "permissions": ["clipboard", "storage"],
        ]
        let data = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: dir.appendingPathComponent("plugin.json"), options: .atomic)
        try page.data(using: .utf8)?.write(
            to: dir.appendingPathComponent("index.html"),
            options: .atomic
        )
        return dir
    }

    enum ScaffoldError: LocalizedError {
        case alreadyExists(String)
        case unsafeID(String)
        var errorDescription: String? {
            switch self {
            case .alreadyExists(let path):
                return "目录已存在：\(path)"
            case .unsafeID(let id):
                return PluginStore.PluginError.unsafeID(id).localizedDescription
            }
        }
    }

    /// 起步页：v2 生命周期 + subInput + db + 复制的最小示例
    private static let page = #"""
<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<title>新插件</title>
<style>
  :root { --panel: #f5f6f8; --border: #e2e4e9; --text: #1d1f24; --sub: #6b7280; --accent: #f97316; }
  @media (prefers-color-scheme: dark) {
    :root { --panel: #26272c; --border: #3a3c43; --text: #ececf0; --sub: #9ca3af; }
  }
  * { box-sizing: border-box; }
  html, body { margin: 0; height: 100%; }
  body {
    background: transparent; color: var(--text);
    font: 13px/1.6 -apple-system, BlinkMacSystemFont, "PingFang SC", sans-serif;
    display: flex; flex-direction: column; gap: 10px; padding: 16px;
  }
  h2 { margin: 0; font-size: 15px; }
  p { margin: 0; font-size: 12px; color: var(--sub); }
  .echo {
    flex: 1; font: 12px ui-monospace, Menlo, monospace; white-space: pre-wrap;
    word-break: break-all; background: var(--panel);
    border: 1px solid var(--border); border-radius: 8px; padding: 10px 12px;
    overflow: auto;
  }
  button {
    align-self: flex-start; font: inherit; color: var(--text);
    background: var(--panel); border: 1px solid var(--border);
    border-radius: 7px; padding: 5px 12px; cursor: pointer;
  }
  button:hover { border-color: var(--accent); }
  button.primary { background: var(--accent); border-color: var(--accent); color: #fff; }
</style>
</head>
<body>
  <h2>新插件起步页</h2>
  <p>事件会打到下面的回显区；改完保存，插件头部会出现「检测到改动 · 点击重载」。</p>
  <div class="echo" id="echo">（等待事件…）</div>
  <button class="primary" id="copy">复制回显内容</button>
<script>
(() => {
  const echo = document.getElementById('echo');
  const log = (tag, text) => {
    echo.textContent = '[' + new Date().toLocaleTimeString() + '] ' + tag + ' ' + (text ?? '') + '\n' + echo.textContent;
  };

  // v2 生命周期
  imac.onPluginEnter(({ keyword, payload }) => log('进入', 'keyword=' + keyword + ' payload=' + payload));
  imac.onPluginOut(() => log('退出', ''));
  imac.onShow(() => log('显示', ''));
  imac.onHide(() => log('隐藏', ''));

  // 输入与回车（v1 兼容：输入变化持续推送）
  imac.onQuery((q, kw) => { if (q) log('输入', '[' + kw + '] ' + q); });
  imac.onEnter(() => log('回车', ''));

  // 二级输入框：常驻，输入实时回调
  imac.subInput(text => log('subInput', text), '二级输入…');

  // 计数器（存储）
  let count = 0;
  imac.dbGet('count').then(({ value }) => { count = (value || 0) + 1; return imac.dbSet('count', count); })
    .then(() => log('计数器', '第 ' + count + ' 次打开'));

  document.getElementById('copy').onclick = () => imac.copyText(echo.textContent);
})();
</script>
</body>
</html>
"""#
}
