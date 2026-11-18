# Iceland：s2idle 内的 powerd 维护执行

日期：2026-11-02。修订状态：需求记录与原生机制核查；按用户要求撤销本轮内核防冻原型，不修改运行策略。

## 当前约束与核查结论

用户要求优先使用原生机制，避免修改内核。本轮新增的 `/dev/s2idle-maintenance` 及 freezer 接入已全部撤销，未部署；下文的 s2idle 内维护执行是需求，不是已实现能力，也不再是获准实施的内核修改方案。

- 当前内核开启 `CONFIG_SUSPEND_FREEZER=y`。`kernel/freezer.c:freezing_slow_path()` 会冻结普通用户态任务，包括 system.slice 中的服务。`PF_NOFREEZE` 没有通用用户态设置接口。
- systemd 的 `systemctl freeze/thaw` 使用 cgroup freezer；`SYSTEMD_SLEEP_FREEZE_USER_SESSIONS=0` 仅取消 systemd 对 user.slice 的额外冻结。两者均不能豁免内核 PM freezer。
- `PF_SUSPEND_TASK` 豁免的是发起冻结的线程。标准 suspend 时，该线程在内核挂起调用中等待恢复，不能同时运行 powerd 的用户态事件循环。`/dev/snapshot` 的 `SNAPSHOT_FREEZE` 属于休眠镜像流程，不是 s2idle 服务豁免接口。
- `CONFIG_SUSPEND_FREEZER=n` 是全局关闭 suspend 冻结，不是按服务豁免；不能用它满足“其他应用走标准冻结”的约束。
- 不改内核可使用 cgroup 选择性冻结、runtime PM 和 CPU idle，保留 powerd 运行。但这不是系统 s2idle，外设能否进入低功耗取决于各驱动的 runtime PM，不能承诺与系统挂起等效。此替代路线尚未启用。

因此，在保留标准 PM freezer 的普通 s2idle 中，尚无核实可用的原生接口实现 powerd 单独防冻；不能用 systemd 配置宣称已实现这一目标。

## 已确定的需求

使用 s2idle 作为基础，仅为 powerd 增加受控的维护执行能力。powerd 在待机期间不被冻结，保持原充电状态机，继续执行 PPS 和温控。维护事件不得使系统进入完整设备恢复和用户态解冻。

- 电源／温控事件、powerd 的 PPS 期限：调度 powerd 和必要内核依赖，完成后等待下一事件，CPU 自然回到 idle。
- 电源键／允许的键盘唤醒、有效的系统唤醒闹钟、powerd 显式请求：退出 s2idle，执行标准设备恢复与用户态解冻。
- 其他应用使用标准 freezer 与标准恢复，不给它们增加专用后台维护协议。
- 不切固定 PDO 来实现休眠；不以“先整机恢复再快速挂起”替代需求。
- 不新增 sleepd，不建立第二套桌面／通知框架。systemd 仍负责一次标准挂起事务。

本修订取代此前固定 PDO 休眠及用户态维护后自动重新 suspend 的设计。

## 原 s2idle 扩展设想（暂停实施）

1. 给受信任的 powerd 提供限定于 s2idle 的 PM freezer 豁免。PF_NOFREEZE 是现有内核基础，不是现成的用户态 systemd 开关。接口不按进程名称匹配，需处理退出、权限及线程生命周期；不能顺带豁免 hibernate。cgroup v2 冻结与 PM freezer 独立，powerd 继续作为 user.slice 之外的 system service。
2. 对确认的维护事件保留 IRQ／消息处理和进程唤醒，不将其升级为完整 system resume。不能粗暴清除全局 wakeup pending，不能吞掉同时到来的电源键或其他有效唤醒。
3. powerd 维护期限与普通唤醒闹钟分开处理。不能按共享 RTC IRQ 名称一概当作维护事件；完整唤醒请求优先。维护中再次设置 PPS 期限时也必须能按时触发，不能依赖仅在首次 suspend 回调中设置的 RTC 闹钟。
4. 验证 PMIC GLINK／消息响应／必要工作队列在 s2idle 中实际可用；只处理发现的依赖，不预先扩展为通用局部恢复框架。硬件常开不自动证明 Linux IRQ、驱动回调与工作队列在挂起期可用。
5. 收窄 powerd 的 uevent 监听，保留电池、供电、必要 Type-C 和 thermal 事件。移除维护期间请求 logind inhibitor 或自动 suspend 的行为；维护期仅依赖内核接口，充电状态机保持共用。

## 已核对的源码事实

- kernel/freezer.c 的 freezing_slow_path() 已识别 PF_NOFREEZE。
- kernel/power/suspend.c 的 s2idle_enter() 等待退出事件；正常可运行任务与 CPU idle 并非同一概念。关键是维护事件不能触发退出循环及 dpm_resume 流程。
- 现有 qcom_battmgr、charge_boost 使用 PMIC GLINK 通路；读取电源属性和发送请求涉及响应等待，需实机验证这一整条通路。
- 当前 powerd 的充电处理可能同步调用 logind Inhibit，故当前实现还不是完全没有用户态依赖。该协调代码需与维护期充电执行分离，不能为此解冻 logind。
- 当前 alarmtimer 的 RTC 设置在 suspend 回调中完成；连续维护并重新设定期限需要单独验证，不能仅靠一次成功唤醒推断正确。

## 原扩展设想的验收要求（保留供评估）

1. 画出实际 PPS 读写和温控通知的最短调用链，确定被冻结／挂起的必要节点。
2. 做受控原型：powerd s2idle 豁免、限定事件分流、显式完整唤醒接口。先验证维护路径，再打包。
3. 30 秒测试中多次处理 PPS／电源事件，验证物理 VBUS 和期限；期间没有 dpm_resume、没有普通应用解冻、无关设备保持挂起。
4. 同时验证电源键和有效闹钟优先退出，不能被维护事件吞掉。测试用户真实按键，不以合成输入代替硬件唤醒验证。
5. 验证 daemon 异常退出、消息超时、维护期间新事件、闹钟重设和同时唤醒的行为；必要时 powerd 显式请求完整恢复处理故障。
6. 统计维护执行时长、IRQ 频率、CPU／平台 idle 驻留和功耗；限制无关调度，不能把普通的短暂 CPU 活动都算成整机恢复。

## 兼容性边界

标准应用在真正 s2idle 时冻结，完整恢复后继续运行。有效唤醒闹钟指内核／systemd 已注册的唤醒型任务，普通应用内部超时不因此自动具备唤醒能力。

“执行路径相同”指 PPS／温控业务共用，不能把依赖已冻结服务的 logind 调用带入维护期。内核完整恢复是否发生必须用 trace 验证；仅屏幕未亮不足以证明实现成功。
