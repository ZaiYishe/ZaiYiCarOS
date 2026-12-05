cmake_minimum_required(VERSION 3.16)

# ★ 版本号的**唯一权威来源**：改这里就够了。
#   它会通过 ZC_VERSION 注入 C++（--version / Host.version → 设置页「关于」），
#   打包脚本再用 `zc-desktop --version` 取出来写进 /etc/zcarplay-release。
project(zcarplay-desktop VERSION 0.3.8 LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_AUTOMOC ON)

find_package(Qt6 REQUIRED COMPONENTS Core Gui Qml Quick QuickControls2 WaylandCompositor DBus Network)

# ── 合成器宿主 ──────────────────────────────────────────────
# 加载 qml/Main.qml，把桌面跑成一个 Wayland 合成器（自带 Shell）。
# QML 路径由 main.cpp 在运行时相对可执行文件定位，也可用环境变量覆盖。
add_executable(zc-desktop
    src/main.cpp
    src/Host.cpp
    src/Host.h
    src/AiService.cpp
    src/AiService.h
    src/BluetoothAgent.cpp
    src/BluetoothAgent.h
    src/AgentBridge.cpp
    src/AgentBridge.h
)
target_link_libraries(zc-desktop PRIVATE
    Qt6::Core
    Qt6::Gui
    Qt6::GuiPrivate
    Qt6::Qml
    Qt6::Quick
    Qt6::QuickControls2
    Qt6::WaylandCompositor
    Qt6::DBus
    Qt6::Network
)

# 版本号注入（由上面的 project(... VERSION ...) 提供）
target_compile_definitions(zc-desktop PRIVATE ZC_VERSION="${PROJECT_VERSION}")

# ── 最小 Wayland 客户端 ─────────────────────────────────────
# 用来验证合成器能正常托管一个普通 xdg 客户端窗口
add_executable(zc-testclient src/testclient_main.cpp)
target_link_libraries(zc-testclient PRIVATE
    Qt6::Core
    Qt6::Gui
    Qt6::Qml
    Qt6::Quick
)
