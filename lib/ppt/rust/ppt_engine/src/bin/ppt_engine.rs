// 桌面端可执行壳：复用 lib 目标的 run_cli。
//   无参数 → stdin 行循环；带参数 → 文件参数模式（Dart runSync 用）。
fn main() {
    ppt_engine::run_cli();
}