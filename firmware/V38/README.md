# Asuka V38

os2_v38 为仪表前端和主题接收、校验、加载及渲染源码。os2_v35 提供复用的头文件和资源，custom_c_sdk 提供链接脚本、接口和启动代码。qemu_only.c 仅供仿真。v38_transfer_test.c 是依赖主机替身的测试源文件。

## 复核自定义模块

使用 Python 3.10 和 riscv32-esp-elf GCC 14.2.0，将工具链 bin 目录加入 PATH，或将 CROSS_COMPILE 设为工具链路径前缀（以 riscv32-esp-elf- 结尾）。在仓库根目录执行：

    python firmware/V38/check_module.py

此命令在临时目录编译 RV32 模块，不连接仪表。预期 SHA-256 为 f8e5552ee9e93c8b993b094e18d5ed2563369c47d091fd5b4c810dce8b644ece。它不是 OTA 文件的哈希。

## 构建边界

完整 OTA 的构建入口为 build_os2_v38.py，依赖原开发环境的目录结构、独立的打包及模拟器工具、1945 解包文件、历史 V21 和 V26 资源、Node canvas 和 Python 依赖。仓库提供定制源码，不能仅凭此目录重新生成整个 OTA。iOS 构建还需自行配置 N3ContainerBase.h、签名及认证材料。请勿提交私钥或车辆日志。

本版本仅经过离线验证。未验证真实写入、回滚及官方 App 共存。详见 [发布记录](https://github.com/topangag/Ninebot_4.3/releases/tag/1.0.14)。