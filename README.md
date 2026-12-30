# Full House Assistant · ESP32 室内空气监测

用 ESPHome 将 ESP32 接入 Home Assistant，每 10 秒更新一次室内空气数据。SCD40 采集 CO₂ 浓度、温度和相对湿度，DS18B20 提供第二路温度读数。Home Assistant 在 Mac 上通过 Docker 运行，可选用 OpenVPN 从外网访问。

## 快速开始

```sh
git clone https://github.com/huangrui1226/full-house-assistant.git
cd full-house-assistant
```

除特别标明外，以下命令均在 Mac 的项目根目录执行。

1. [启动 Home Assistant](#macos-启动-home-assistant)。从旧 Mac 迁移时，先[恢复备份](#备份与迁移)。
2. [接线、刷写并配对 ESP32](#刷写-esp32)。设备已刷写且已配对时可跳过。
3. 如需离家查看数据，配置 [OpenVPN 远程访问](#openvpn-远程访问)。

## 凭据与隐私

- [密钥模板](secrets.example.yaml) 只含占位符。Wi-Fi 密码和设备密钥请填写在本机的 `secrets.yaml` 中。
- `Docker/homeassistant/config/` 包含账号、令牌和设备数据。编译后的固件包含 Wi-Fi 凭据，`.ovpn` 文件包含私钥。请在仓库外加密备份，勿将这些文件上传到 GitHub 或附在 Issue 中。
- 提交前用 `git diff --cached` 检查内容。分享日志和截图时，先遮盖密钥、令牌、地址和设备标识。若凭据已公开，请立即撤销或更换。

## macOS 启动 Home Assistant

```sh
brew install --cask docker-desktop
open -a Docker
```

首次启动时登录 Docker Desktop，在 Settings → Resources → Network 勾选 [Enable host networking](https://docs.docker.com/engine/network/drivers/host/#docker-desktop)，点击 Apply & restart。

```sh
docker compose -f Docker/homeassistant/compose.yaml up -d
```

打开 [http://localhost:8123](http://localhost:8123)。离家后可通过 [OpenVPN 远程访问](#openvpn-远程访问)。**请勿将 8123 端口暴露到公网。**

已有本机配置时用原账号登录。仅克隆仓库时按提示创建账号。要保留原账号和历史记录，请在首次启动前按[备份与迁移](#备份与迁移)恢复完整目录。

## 刷写 ESP32

### 接线与配置

[主配置](air-monitor.yaml) 使用 ESP32 Dev Module（`esp32dev`）、8 MB 闪存及 ESP-IDF。请先核对开发板型号和闪存容量，断电后按引脚标识接线。两个传感器共用 3V3 和 GND。

| 传感器 | ESP32 3V3 | ESP32 GND | 数据线 |
| --- | --- | --- | --- |
| SCD40 | VCC | GND | SCL → D22，SDA → D21 |
| DS18B20 | VDD | GND | DQ → D23（GPIO23） |

DS18B20 的 **DQ 与 3V3 之间**接一只 [4.7 kΩ 上拉电阻](https://esphome.io/components/one_wire/#hardware)。模块已带上拉电阻时无需另加。

```sh
brew install esphome
cp -n secrets.example.yaml secrets.yaml
```

仅在本机 `secrets.yaml` 中替换模板占位符。填写 2.4 GHz Wi-Fi 的 `wifi_ssid` 和 `wifi_password`，编译时会写入固件。新设备用 `openssl rand -base64 32` 生成独立的 `air_monitor_api_key`。迁移现有设备时从加密备份恢复密钥。若原密钥曾提交到 Git，请生成新密钥、重新刷写设备并在 Home Assistant 中更新配对。

运行 `esphome config air-monitor.yaml` 校验配置。看到 `Configuration is valid!` 后再连接开发板。

### USB 刷写

1. 在 Mac 上运行 `ls /dev/cu.*`，用 USB 数据线连接 ESP32 后再运行一次。新增的串口就是开发板，下面以 `/dev/cu.usbserial-10` 为例。
2. 将命令中的串口换成实际值，执行后等待编译和写入完成，期间不要拔线。

   ```sh
   esphome run air-monitor.yaml --device /dev/cu.usbserial-10
   ```

3. 如果一直停在 `Connecting...`，按住 **BOOT**，短按一下 **EN**，开始写入后松开 **BOOT**。

### 确认刷写结果

写入后 ESP32 会重启。确认日志中有 Wi-Fi 连接和传感器读数，按 `Ctrl+C` 退出日志。

在 Home Assistant 的「设置 → 设备与服务 → 添加集成 → ESPHome」中配对，填写设备 IP、端口 `6053` 和 `air_monitor_api_key` 的值。确认「室内空气」下的四个实体持续更新。

| 实体名称 | 传感器 | 读数 |
| --- | --- | --- |
| `CO2` | SCD40 | CO₂ 浓度 |
| `Temperature` | SCD40 | 温度 |
| `Humidity` | SCD40 | 相对湿度 |
| `DS18B20 Temperature` | DS18B20 | 探头温度 |

以后只看日志时，运行 `esphome logs air-monitor.yaml --device air-monitor.local`。若域名无法解析，换成设备的局域网 IP。

## OpenVPN 远程访问

家里的 Mac 和 iPhone 都主动连接云服务器（ECS），家中无需公网 IP 或端口映射。连接后，在 iPhone 上打开 [http://10.8.0.2:8123](http://10.8.0.2:8123)，用原有 Home Assistant 账号登录。

[部署脚本](scripts/setup-home-openvpn.sh) 为 ECS、Mac、iPhone 分别分配 `10.8.0.1`、`10.8.0.2`、`10.8.0.3`。客户端之间只允许 iPhone 主动访问 Mac 的 TCP 8123 端口，普通上网流量不走 VPN。两端的 VPN 隧道都在 ECS 终止，请使用可信的服务器。

脚本会以 root 权限修改 ECS 的 OpenVPN 配置和防火墙规则，并在服务器保留未设置口令的 CA 和设备私钥。部署前请审阅脚本，限制服务器管理权限。清理临时导出目录后，服务器上的原始密钥仍会保留。

### 首次部署

准备一台有公网 IPv4 的 Ubuntu 22.04 ECS，使用有 `sudo` 权限的 SSH 账号。确认 `/dev/net/tun` 可用、UDP 1194 未被占用，且 `10.8.0.0/24` 与现有网络不冲突。在 [ECS 安全组](https://help.aliyun.com/zh/ecs/user-guide/security-group-rules)和已启用的主机防火墙中允许两端访问 **UDP 1194**，保留 SSH 规则。

在 **Mac** 上将示例公网 IP 和用户名换成实际值。以下命令通过 SSH 在 ECS 上安装依赖并运行脚本。已安装依赖时可跳过第一条 `ssh` 命令。

```sh
ECS_IP=203.0.113.10
ECS_USER=ubuntu
ssh -t "$ECS_USER@$ECS_IP" 'sudo apt-get update && sudo apt-get install -y openvpn easy-rsa openssl iproute2 iptables procps'
scp scripts/setup-home-openvpn.sh "$ECS_USER@$ECS_IP:~/"
ssh -t "$ECS_USER@$ECS_IP" "sudo bash ~/setup-home-openvpn.sh '$ECS_IP' '$ECS_USER'"
```

脚本签发证书，启动 `openvpn-server@home` 并设置开机自启。成功后应看到 `tun-ha` 的地址为 `10.8.0.1/24`、`forwarding = 1`、UDP 1194 正在监听，以及下载配置的命令。

### 下载配置并连接

1. **Mac** 上执行脚本末尾打印的 `umask 077`、`scp` 和 `open` 命令。每次导出的临时目录名都不同。确认已下载 `mac.ovpn` 和 `iphone.ovpn` 后，在 **ECS** 上执行脚本打印的清理命令。两份配置都含私钥，请保存在仓库外，不要提交或公开分享。
2. **Mac** 上用 OpenVPN Connect [导入](https://openvpn.net/connect-docs/import-profile/) `mac.ovpn` 并连接。可在 Settings → Launch Option 中选择 [Connect latest](https://openvpn.net/connect-docs/tutorials/tutorial--set-launch-options--windows-and-macos/)，让应用重启后尝试连接上次使用的配置。离家期间保持 Mac 联网且不休眠，确保 Docker、Home Assistant 和 VPN 持续运行。
3. **iPhone** 上安装 OpenVPN Connect，通过 AirDrop 接收 `iphone.ovpn`，导入并允许添加 VPN 配置。关闭 Wi-Fi，使用蜂窝网络连接 VPN，再用 Safari 打开 [http://10.8.0.2:8123](http://10.8.0.2:8123)，确认「室内空气」读数持续更新。以后离家时先连接 VPN，再打开该地址。

### 中断后续跑与排查

首次部署会拒绝覆盖已有文件。若配置和证书已经生成，但启动检查中断或需要重新导出配置，可用 `--resume` 复用原证书。在 **Mac** 上设置好前面的 `ECS_IP` 和 `ECS_USER` 后执行以下命令。若本地脚本有更新，先重新执行上传脚本的 `scp` 命令。

```sh
ssh -t "$ECS_USER@$ECS_IP" "sudo bash ~/setup-home-openvpn.sh --resume '$ECS_IP' '$ECS_USER'"
```

若提示 `Cannot resume: missing ...`，请检查或从备份恢复缺失的文件。若 VPN 连接超时，先核对公网 IP 和 UDP 1194 入站规则，再在 **ECS** 上检查实例、隧道和监听端口。

```sh
sudo systemctl status openvpn-server@home --no-pager
sudo journalctl -u openvpn-server@home -n 30 --no-pager
ip -br addr show tun-ha
sysctl net.ipv4.conf.tun-ha.forwarding
sudo ss -Hlunp 'sport = :1194'
```

日志出现 `Initialization Sequence Completed` 表示初始化完成。若两端均已连接但网页打不开，先在 Mac 上确认 [http://localhost:8123](http://localhost:8123) 可访问，再核对两端是否分别导入了对应配置。请用实际网页验证，VPN 转发规则不放行 `ping`。

## 备份与迁移

Git 克隆不包含账号、已配对设备、自动化或历史数据。请在仓库外保存加密备份，避免将备份或私钥强制加入 Git。

1. 在旧 Mac 执行 `docker compose -f Docker/homeassistant/compose.yaml stop`，等数据库停止写入。
2. 复制整个 `Docker/homeassistant/`（含 `config/.storage/` 和数据库）。如需维护固件，另存根目录下 Git 忽略的 `secrets.yaml`。
3. 在新 Mac 启动前将备份放回项目对应位置，按上文启动并确认历史记录和传感器读数正常。迁移期间保持旧容器停止。

## 许可证

本项目采用 [MIT 许可证](LICENSE)。Home Assistant、ESPHome、OpenVPN 等第三方软件遵循各自的许可证。
