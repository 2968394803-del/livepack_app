$utf8NoBom = New-Object System.Text.UTF8Encoding $false
$mainPath = Join-Path $PWD 'lib/main.dart'
$content = [System.IO.File]::ReadAllText($mainPath, $utf8NoBom)

# 强化接收回调逻辑
$oldTarget = @'
       setState(() {
         _setSinglePreview(
           _BatchPreviewItem(
             name: fileName,
             displayPath: cachedPath,
             openPath: cachedPath,
             photo: unpacked,
           ),
         );
         _currentNavIndex = 0;
         _statusText = '已接收：$fileName';
       });