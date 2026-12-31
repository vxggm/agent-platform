// 内置 PPT 模板库（放 AI 工作区用，ppt_template 工具 & 新建入口共用）。
// 格式与 md_deck.dart 的片源约定一致；动画块直接可演。
class PptTemplate {
  const PptTemplate({
    required this.id,
    required this.name,
    required this.desc,
    required this.files,
  });

  final String id;
  final String name;
  final String desc;

  /// 相对路径 → 内容（与 ide_templates 的 Map<String,String> 结构对齐）。
  final Map<String, String> files;
}

const pptTemplates = <PptTemplate>[
  PptTemplate(
    id: 'business',
    name: '商务汇报（深蓝）',
    desc: '6 页：封面 / 议程 / 数据页 / 对比页 / 里程碑 / 结尾',
    files: {
      'ppt/business.deck.md': '''bg:#0F4C81
# 2026 年度业务汇报
## Cocoon AI · 产品与增长
```anim
target: box2
effect: float_in
trigger: after_prev
dur: 600
```
```anim
target: box3
effect: fly_in
trigger: after_prev
dir: l
dur: 500
```
---
bg:#FFFFFF
# 议程
- 全年关键指标回顾
- 两条产品线进展
- 明年三个增长杠杆
```anim
target: box2
effect: wipe
trigger: with_prev
dur: 450
```
---
bg:#F5F6F8
# 关键指标
- 日活 128 万，同比 +86%
- 付费转化率 4.7%，环比 +0.9pp
- NPS 62，行业 Top 10%
```anim
target: box2
effect: zoom_in
trigger: auto
dur: 500
```
---
bg:#FFFFFF
# 两条产品线对比
## IDE 与终端
- IDE：预览首帧 300ms，周留存 71%
- 终端：日均会话 3.2 次，工具链安装率 58%
---
bg:#0F4C81
# 里程碑
- Q1 立项，Q2 MVP，Q3 全平台
- 12 月完成 2.2.3 收口与首发 Release
---
bg:#1A1A1A
# 谢谢
## Q & A
```anim
target: box2
effect: pulse
trigger: auto
dur: 800
easing: spring
```''',
      'ppt/README.md': '''# PPT 工作目录
- business.deck.md：商务汇报模板（深蓝）
- 生成命令：让 AI 调 ppt_generate，source_path 指到本目录下的 deck.md
- 片源语法：--- 分页 / # 标题 / ## 副标题 / - 要点 / bg:#RRGGBB / ```anim 动画块''',
    },
  ),
  PptTemplate(
    id: 'tech',
    name: '技术分享（墨绿）',
    desc: '5 页：架构 / 难点 / 方案 / 数据 / 展望，带路径动画',
    files: {
      'ppt/tech.deck.md': '''bg:#123D2F
# Rust 动画引擎实践
## 从 PowerPoint 语义到 60fps 采样
---
bg:#FFFFFF
# 总体架构
- Rust 采样器：17 效果 × 7 缓动，纯函数无副作用
- Dart 渲染层：Transform 组合 alpha/scale/rotate
- 三通道：FFI / 子进程 / 纯 Dart 兜底
```anim
target: box2
effect: wipe
trigger: auto
dir: r
dur: 600
```
---
bg:#FFFFFF
# 三个难点
## 时序语义
- with_click / with_prev / after_prev 三种排布互相组合
## 帧稳定
- 固定步长采样，掉帧时时间仍连续
## 内存
- 60fps × 3s ≈ 180 帧 JSON ≈ 1.2MB，流式消费
---
bg:#F5F6F8
# 性能数据
- 单页 5 动画采样全时间线 < 8ms（骁龙 8 Gen2）
- 引擎 .so 体积 380KB（opt-level=3 + LTO）
- 兜底采样器 < 2ms，误差 < 0.5%
---
bg:#123D2F
# 展望
- 支持自定义贝塞尔缓动
- 3D 旋转入场（模拟 PowerPoint Morph）
```anim
target: box2
effect: path_arc
kind: motion
trigger: auto
dur: 900
easing: ease_in_out
```''',
      'ppt/README.md': '# PPT 工作目录\n- tech.deck.md：技术分享模板（墨绿）\n- 让 AI 调 ppt_generate 生成 pptx，ppt_preview 直接演动画',
    },
  ),
  PptTemplate(
    id: 'edu',
    name: '课程讲义（暖橙）',
    desc: '5 页教学结构：目标 / 概念 / 例题 / 练习 / 小结',
    files: {
      'ppt/edu.deck.md': '''bg:#B45309
# 第四课 · 一元二次方程
## 初中数学 · 45 分钟
---
bg:#FFFFFF
# 学习目标
- 会用求根公式解一般形式
- 理解判别式与根的个数的关系
---
bg:#F5F6F8
# 概念回顾
## 一般形式
- ax² + bx + c = 0（a ≠ 0）
- 判别式 Δ = b² − 4ac
---
bg:#FFFFFF
# 例题精讲
- 解方程 x² − 5x + 6 = 0
- Δ = 25 − 24 = 1 > 0，两实根
- x = (5 ± 1) / 2 → x₁ = 3, x₂ = 2
```anim
target: box2
effect: fly_in
trigger: after_prev
dir: u
dur: 500
easing: ease_out_back
```
---
bg:#B45309
# 本课小结
- 求根公式是万能钥匙
- Δ 定根的个数：正二、零一、负零''',
      'ppt/README.md': '# PPT 工作目录\n- edu.deck.md：课程讲义模板（暖橙）',
    },
  ),
  PptTemplate(
    id: 'dark',
    name: '路演发布（暗夜）',
    desc: '4 页发布会风格：大标题 / 卖点 / 对比 / CTA，弹簧缓动',
    files: {
      'ppt/dark.deck.md': '''bg:#0D0D12
# Cocoon AI 2.3
## 把 PowerPoint 装进口袋
```anim
target: box2
effect: zoom_in
trigger: auto
dur: 700
easing: spring
```
---
bg:#0D0D12
# 三个卖点
- 60fps 全动画复刻
- 加密 pptx 端到端
- AI 一句话出整套
```anim
target: box2
effect: fly_in
trigger: after_prev
dir: l
dur: 450
```
```anim
target: box3
effect: fly_in
trigger: after_prev
dir: r
dur: 450
```
---
bg:#14141C
# 和桌面版对比
- 打开速度：冷启动 < 1.2s
- 体积：APK 增量 < 1MB
- 编辑：手机上直接改字改色
---
bg:#0D0D12
# 现在就开始
## 底栏 </> → PPT 编辑
```anim
target: box3
effect: pulse
trigger: auto
dur: 900
easing: spring
```''',
      'ppt/README.md': '# PPT 工作目录\n- dark.deck.md：路演发布模板（暗夜）',
    },
  ),
];

/// 找模板（id 匹配，找不到回第一个）。
PptTemplate pptTemplateById(String id) {
  for (final t in pptTemplates) {
    if (t.id == id) return t;
  }
  return pptTemplates.first;
}