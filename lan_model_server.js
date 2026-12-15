const http = require('http');
const fs = require('fs');
const path = require('path');

const PORT = 8899;
const ZIP_PATH = path.join(__dirname, 'dist', 'OfflineTranslatorModels.zip');
const IPA_PATH = path.join(__dirname, 'dist', 'OfflineTranslator-ios-arm64.ipa');

const server = http.createServer((req, res) => {
  const urlPath = (req.url || '/').split('?')[0];

  if (urlPath === '/OfflineTranslatorModels.zip') {
    if (!fs.existsSync(ZIP_PATH)) {
      res.writeHead(404, { 'Content-Type': 'text/plain; charset=utf-8' });
      res.end('未找到 OfflineTranslatorModels.zip');
      return;
    }
    const stat = fs.statSync(ZIP_PATH);
    const total = stat.size;
    const range = req.headers.range;

    if (range) {
      const parts = range.replace(/bytes=/, '').split('-');
      const start = parseInt(parts[0], 10);
      const end = parts[1] ? parseInt(parts[1], 10) : total - 1;
      if (start >= total || end >= total) {
        res.writeHead(416, { 'Content-Range': `bytes */${total}` });
        res.end();
        return;
      }
      res.writeHead(206, {
        'Content-Range': `bytes ${start}-${end}/${total}`,
        'Accept-Ranges': 'bytes',
        'Content-Length': end - start + 1,
        'Content-Type': 'application/zip',
        'Content-Disposition': 'attachment; filename="OfflineTranslatorModels.zip"'
      });
      fs.createReadStream(ZIP_PATH, { start, end, highWaterMark: 256 * 1024 }).pipe(res);
    } else {
      res.writeHead(200, {
        'Content-Length': total,
        'Accept-Ranges': 'bytes',
        'Content-Type': 'application/zip',
        'Content-Disposition': 'attachment; filename="OfflineTranslatorModels.zip"'
      });
      fs.createReadStream(ZIP_PATH, { highWaterMark: 256 * 1024 }).pipe(res);
    }
    return;
  }

  const sizeMB = fs.existsSync(ZIP_PATH)
    ? (fs.statSync(ZIP_PATH).size / (1024 * 1024)).toFixed(1)
    : '0';

  res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' });
  res.end(`<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1">
<title>离线同传 · 模型直传</title>
<style>
  body { background:#0d131f; color:#fff; font-family:-apple-system,BlinkMacSystemFont,sans-serif; padding:24px 18px; margin:0; }
  .card { background:#172235; border-radius:16px; padding:22px 18px; box-shadow:0 8px 24px rgba(0,0,0,0.35); }
  h2 { margin:0 0 10px 0; font-size:20px; color:#5ce1ff; }
  p { font-size:14px; line-height:1.6; color:#cbd5e1; }
  .btn { display:block; text-align:center; background:#10b981; color:#000; font-weight:700; font-size:17px; text-decoration:none; padding:16px 14px; border-radius:12px; margin:18px 0; }
  ol { padding-left:20px; font-size:14px; line-height:1.75; color:#e2e8f0; }
</style>
</head>
<body>
  <div class="card">
    <h2>📦 iPhone 离线同传模型包直传</h2>
    <p>已直接连通你的 Windows 电脑（全程走本地 USB/局域网，<b>零手机流量</b>）。</p>
    <a class="btn" href="/OfflineTranslatorModels.zip">⬇ 点击下载离线模型包 (${sizeMB} MB)</a>
    <ol>
      <li>点击上方绿色按钮，在 Safari 弹出的提示中点 <b>「下载」</b>（可在地址栏旁蓝色小箭头查看进度，几十秒即下完）；</li>
      <li>下载完成后，打开手机桌面上的 <b>「离线同传」</b> App；</li>
      <li>切换到右下角 <b>「文本 & 模型」</b> 页，点击 <b>「方式 A：从 iPhone『文件』App 选择模型 ZIP 包导入」</b>；</li>
      <li>在「最近项目 / 下载项」中点一下刚下载的 <b>OfflineTranslatorModels.zip</b>，几秒自动解压完即可永久断网使用！</li>
    </ol>
  </div>
</body>
</html>`);
});

server.listen(PORT, '0.0.0.0', () => {
  console.log(`LAN Model Transfer Server listening on 0.0.0.0:${PORT}`);
});
