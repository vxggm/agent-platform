// 内置新手教程课程与项目模板（全中文，照 AIDE 新手课程体验定制）。
//
// 课程结构：
//   lesson 卡片（标题 / 中文讲解 / 目标文件）→ 代码编辑器 → 点 ▶「运行预览」
//   → 预览窗显示结果 + 蓝色成功横幅「运行成功！点击「下一课」继续学习」。
import 'dart:io';

class IdeLesson {
  const IdeLesson({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.guide,
    required this.targetFile,
    required this.files,
    required this.tip,
  });

  final int id;
  final String title;
  final String subtitle;
  final String guide;
  final String targetFile;
  final Map<String, String> files;
  final String tip;
}

/// 安卓 AndroidManifest 基础模板（供课程打包使用）。
String _manifest(String pkg, String label) => '''<?xml version="1.0" encoding="utf-8"?>
<manifest xmlns:android="http://schemas.android.com/apk/res/android"
    package="$pkg"
    android:versionCode="1"
    android:versionName="1.0">
    <uses-sdk android:minSdkVersion="24" android:targetSdkVersion="30" />
    <application android:label="$label" android:theme="@android:style/Theme.Material.Light.NoActionBar">
        <activity android:name=".MainActivity" android:exported="true">
            <intent-filter>
                <action android:name="android.intent.action.MAIN" />
                <category android:name="android.intent.category.LAUNCHER" />
            </intent-filter>
        </activity>
    </application>
</manifest>''';

const List<IdeLesson> kIdeLessons = <IdeLesson>[
  IdeLesson(
    id: 1,
    title: '第 1 课：你好，世界',
    subtitle: '认识你的第一个手机界面',
    guide: '每个安卓界面都由「布局文件（XML）」决定长什么样。下面 res/layout/main.xml 里有一个文本控件 TextView，文字是 @string/hello。点下方「运行预览」，马上就能看到效果！',
    targetFile: 'res/layout/main.xml',
    files: <String, String>{
      'AndroidManifest.xml':
          '<?xml version="1.0" encoding="utf-8"?>\n<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="com.example.hello" android:versionCode="1" android:versionName="1.0">\n  <uses-sdk android:minSdkVersion="24" android:targetSdkVersion="30" />\n  <application android:label="你好世界" android:theme="@android:style/Theme.Material.Light.NoActionBar">\n    <activity android:name=".MainActivity" android:exported="true">\n      <intent-filter>\n        <action android:name="android.intent.action.MAIN" />\n        <category android:name="android.intent.category.LAUNCHER" />\n      </intent-filter>\n    </activity>\n  </application>\n</manifest>\n',
      'res/layout/main.xml': '''<?xml version="1.0" encoding="utf-8"?>
<LinearLayout xmlns:android="http://schemas.android.com/apk/res/android"
    android:layout_width="match_parent"
    android:layout_height="match_parent"
    android:gravity="center"
    android:orientation="vertical"
    android:padding="24dp">
    <TextView
        android:layout_width="wrap_content"
        android:layout_height="wrap_content"
        android:text="你好，世界！"
        android:textSize="24sp"
        android:textColor="#1976D2" />
</LinearLayout>
''',
      'src/com/example/hello/MainActivity.java': '''package com.example.hello;

import android.app.Activity;
import android.os.Bundle;

public class MainActivity extends Activity {
    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        setContentView(R.layout.main);
    }
}
''',
      'res/values/strings.xml': '<?xml version="1.0" encoding="utf-8"?>\n<resources>\n  <string name="app_name">你好世界</string>\n  <string name="hello">你好，世界！</string>\n</resources>\n',
    },
    tip: '小练习：把「你好，世界！」改成你的名字，再点一次 ▶ 看预览！',
  ),
  IdeLesson(
    id: 2,
    title: '第 2 课：修改颜色与字号',
    subtitle: '让文字变得更好看',
    guide: '在 TextView 里有两个常用属性：android:textColor 控制文字颜色（如 #E91E63 玫红、#4CAF50 绿色），android:textSize 控制字号。试着修改它们后点「运行预览」。',
    targetFile: 'res/layout/main.xml',
    files: <String, String>{
      'res/layout/main.xml': '''<?xml version="1.0" encoding="utf-8"?>
<LinearLayout xmlns:android="http://schemas.android.com/apk/res/android"
    android:layout_width="match_parent"
    android:layout_height="match_parent"
    android:gravity="center"
    android:orientation="vertical"
    android:padding="24dp">
    <TextView
        android:layout_width="wrap_content"
        android:layout_height="wrap_content"
        android:text="我的第一个彩色界面"
        android:textSize="28sp"
        android:textColor="#E91E63" />
    <TextView
        android:layout_width="wrap_content"
        android:layout_height="wrap_content"
        android:layout_marginTop="12dp"
        android:text="试着把颜色改成 #4CAF50 看看效果"
        android:textSize="16sp"
        android:textColor="#666666" />
</LinearLayout>
''',
    },
    tip: '常用颜色：#F44336 红、#2196F3 蓝、#4CAF50 绿、#FF9800 橙、#9C27B0 紫。',
  ),
  IdeLesson(
    id: 3,
    title: '第 3 课：加一个按钮',
    subtitle: 'Button 控件与居中排版',
    guide: '在垂直 LinearLayout 里，每个控件按从上到下排列。加一个 Button，设置 android:text 为按钮文字、android:layout_marginTop 为与上方的间距。点「运行预览」看看效果！',
    targetFile: 'res/layout/main.xml',
    files: <String, String>{
      'res/layout/main.xml': '''<?xml version="1.0" encoding="utf-8"?>
<LinearLayout xmlns:android="http://schemas.android.com/apk/res/android"
    android:layout_width="match_parent"
    android:layout_height="match_parent"
    android:gravity="center"
    android:orientation="vertical"
    android:padding="24dp">
    <TextView
        android:layout_width="wrap_content"
        android:layout_height="wrap_content"
        android:text="点下面的按钮试试"
        android:textSize="22sp"
        android:textColor="#212121" />
    <Button
        android:layout_width="wrap_content"
        android:layout_height="wrap_content"
        android:layout_marginTop="20dp"
        android:text="我是按钮"
        android:textColor="#FFFFFF"
        android:backgroundTint="#2196F3" />
</LinearLayout>
''',
    },
    tip: '在真实 App 中按钮点击逻辑写在 MainActivity.java 里，可用「完整打包」生成真 APK 体验。',
  ),
  IdeLesson(
    id: 4,
    title: '第 4 课：网页小游戏卡片',
    subtitle: 'HTML + JavaScript 真·0 构建预览',
    guide: 'IDE 内置了本地网页预览服务！HTML/CSS/JS 文件点 ▶ 运行完全不用打包，0.1 秒直接出效果。下面是一个能点的计数卡片，试着改改颜色和文字。',
    targetFile: 'index.html',
    files: <String, String>{
      'index.html': '''<!DOCTYPE html>
<html lang="zh-CN">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0">
  <title>我的计数卡片</title>
  <style>
    body { font-family: sans-serif; background: #f0f4ff; display: flex; align-items: center; justify-content: center; min-height: 90vh; margin: 0; }
    .card { background: white; border-radius: 20px; padding: 32px; text-align: center; box-shadow: 0 8px 24px rgba(0,0,0,0.08); width: 240px; }
    h1 { font-size: 40px; color: #3b5bfd; margin: 10px 0 20px; }
    button { background: #3b5bfd; color: white; border: none; padding: 12px 24px; font-size: 16px; border-radius: 999px; cursor: pointer; }
  </style>
</head>
<body>
  <div class="card">
    <div>你已经点击了</div>
    <h1 id="num">0</h1>
    <button onclick="add()">点我加一</button>
  </div>
  <script>
    let n = 0;
    function add() {
      n++;
      document.getElementById('num').innerText = n;
    }
  </script>
</body>
</html>
''',
    },
    tip: '网页项目修改后保存（点「保存」）再点 ▶，预览实时刷新，0 秒构建！',
  ),
];

/// 把模板/课程文件写入指定项目目录（不覆盖已存在文件，除非 overwrite=true）。
Future<void> writeTemplateFiles(
  String root,
  Map<String, String> files, {
  bool overwrite = true,
}) async {
  final base = Directory(root);
  if (!await base.exists()) await base.create(recursive: true);
  for (final entry in files.entries) {
    final f = File('$root/${entry.key}');
    if (!overwrite && await f.exists()) continue;
    await f.parent.create(recursive: true);
    await f.writeAsString(entry.value);
  }
}

/// 空白安卓项目模板（给用户从零开始写）。
Map<String, String> emptyAndroidTemplate() {
  const pkg = 'com.example.myapp';
  return {
    'AndroidManifest.xml': _manifest(pkg, '我的应用'),
    'res/layout/main.xml': '''<?xml version="1.0" encoding="utf-8"?>
<LinearLayout xmlns:android="http://schemas.android.com/apk/res/android"
    android:layout_width="match_parent"
    android:layout_height="match_parent"
    android:gravity="center"
    android:orientation="vertical"
    android:padding="24dp">
    <TextView
        android:layout_width="wrap_content"
        android:layout_height="wrap_content"
        android:text="开始编写我的应用"
        android:textSize="22sp"
        android:textColor="#333333" />
</LinearLayout>
''',
    'src/com/example/myapp/MainActivity.java': '''package $pkg;

import android.app.Activity;
import android.os.Bundle;

public class MainActivity extends Activity {
    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        setContentView(R.layout.main);
    }
}
'''.replaceAll('\$pkg', pkg),
    'src/com/example/myapp/GameMain.java': '''package $pkg;

import android.app.Activity;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.view.MotionEvent;
import android.view.SurfaceView;
import android.view.View;

/**
 * 完整预览入口：IDE 点「完整预览」时，宿主反射调用 createView(Activity)。
 * 只依赖 android.jar，无需 R.java / 资源编译 / 打包签名，游戏逻辑真跑。
 */
public class GameMain {
    public static View createView(final Activity activity) {
        return new SurfaceView(activity) {
            private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
            private float x = 120, y = 120;
            private boolean running = true;
            private Thread loop;

            {
                setBackgroundColor(Color.rgb(0x1E, 0x1F, 0x22));
                loop = new Thread(new Runnable() {
                    @Override public void run() {
                        while (running) {
                            Canvas c = null;
                            try {
                                c = getHolder().lockCanvas();
                                if (c != null) {
                                    c.drawColor(Color.rgb(0x1E, 0x1F, 0x22));
                                    paint.setColor(Color.rgb(0x34, 0x78, 0xF6));
                                    c.drawCircle(x, y, 36, paint);
                                }
                            } finally {
                                if (c != null) getHolder().unlockCanvasAndPost(c);
                            }
                            try { Thread.sleep(16); } catch (InterruptedException ignored) {}
                        }
                    }
                });
                loop.start();
            }

            @Override public boolean onTouchEvent(MotionEvent e) {
                x = e.getX();
                y = e.getY();
                return true;
            }

            @Override protected void onDetachedFromWindow() {
                running = false;
                super.onDetachedFromWindow();
            }
        };
    }

    public static void onDestroy() {
        // 可选：宿主退出预览时回调
    }
}
'''.replaceAll('\$pkg', pkg),
    'res/values/strings.xml': '<?xml version="1.0" encoding="utf-8"?>\n<resources>\n  <string name="app_name">我的应用</string>\n</resources>\n',
  };
}

/// 空白网页项目模板。
Map<String, String> emptyWebTemplate() => {
      'index.html': kIdeLessons[3].files['index.html']!,
    };