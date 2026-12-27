# MH Wilds Practice Arena（怪物猎人荒野 练习场）

一个 [REFramework](https://github.com/praydog/REFramework) 脚本 mod：在一块又大又空又平的地板上，和任意一只大型怪物单挑，可以快速进场、快速重开、快速上 buff，并带一个"招式预判"提示条。目标是把地形的干扰去掉，只练打架。

> **开发版（dev）**：功能在持续调整，部分功能还没有在游戏里验证过（见下方"当前状态"）。仅供单人离线练习使用，风险自负。

English summary: a REFramework script mod for Monster Hunter Wilds (Steam). It flattens the ground of the map you are on into a large empty practice floor, spawns any large monster (normal / tempered / arch-tempered, chosen strength), gives quick reset and buffs, and shows a timeline that learns each monster's moves and cues the moment to dodge. Development build, single-player only, use at your own risk. See the English notes at the end.

## 功能

- **平地练习场**：进入任务地图后按 `F8`，把当前地图的地面变成一块平地，隐藏场景物件，铺上带网格的地板。再按 `F8` 恢复原样。
- **场地边界和自动拉回**（竞技场地图）：橙色线圈出怪物 AI 正常工作的范围。练习模式里跑出线外 5 米以上、持续 1.5 秒，会自动传回场地中心（菜单里可以关）。
- **刷任意大型怪**：从列表里选怪，可选普通 / 历战 / 历战王，可选强度（游戏难度表里的档位）、血量浮动和额外血量倍率。新怪会替换当前的怪。
- **快速重开**：`F7` 把同一只怪重新刷一只，并给猎人回满。
- **快速准备**：`F6` 回血、磨刀、上 buff（鬼人药、硬化药、种子、粉尘等，可勾选）。
- **不会猫车**：练习模式里致命一击只留 1 血并回满。也可以勾选"怪物不死"。菜单里还有一个默认关闭的选项，让不猫车在不进练习模式的普通任务里也生效（地图保持原样）。
- **招式预判（Move reader）**：屏幕上显示怪当前的招式和一条时间线，在该闪避 / 防御 / 见切的时刻给出提示。
  - 靠"看"学习：读取怪每一招的攻击判定框，不用挨打也能学会；会按你站的位置计算判定什么时候到你身上。
  - 靠"挨打"学习：光束、延迟爆炸这类飞行道具靠被命中的时刻来记。落雷这类有地面预告的，会按你站的位置判断打不打得到你。
  - 读游戏自己的动画数据：哪怕是第一次见到的招式，也能知道判定在第几帧打开。每种怪第一次遇到时自动读取一次，约 10 到 20 秒。
  - 会学习你自己各种回避动作的无敌时间（按武器分别记录）。
  - 每次被命中后会统计"提示提前了多久"，用来衡量预判准不准。
- **战斗录制与离线回放（开发用，默认关闭）**：把预判用到的原始数据逐帧录下来，可以在游戏外用同一份预判代码回放，改逻辑后不用重新打就能对比效果。正常游玩和学习新怪的招式都不需要它；要用时在 `Move reader` 里勾选 `Record my fights`，每分钟约写 0.5 MB。

### 时间线怎么看

![时间线](docs/timeline.png)

（根据录下的一场煌雷龙战斗在游戏外画出的示意图，和游戏里的画法相同。）

时间从右往左走，白色竖线是"现在"。

| 颜色 | 含义 |
|---|---|
| 绿色 | 该出手的时间段，每行是你的一个动作（图里是见切斩和两个方向的回避）。白线进入绿色时就按 |
| 红色 | 攻击碰到你的时刻。暗红色表示判定会开，但碰不到你现在站的位置 |
| 紫色 | 怪物身体的攻击判定处于打开状态的时间段，来自游戏的动画数据 |
| 青色 | 怪物的飞行道具（光束、落雷、冲击波）存在的时间段。细青线表示"这一刻会生成东西"，还没观察过它持续多久 |

紫色和青色只说明"什么时候有判定"，不代表会打到你；要不要出手看绿色。

## 安装

需要：

1. 怪物猎人荒野（Steam 版）。
2. REFramework 的 nightly 版（需要支持 `pak_mods` 目录的版本，开发时用的是 nightly-01480）。把它的 `dinput8.dll` 放进游戏目录。

安装本 mod：从 [Releases](../../releases) 下载压缩包，解压到游戏目录（`MonsterHunterWilds.exe` 所在的文件夹）。压缩包里有三部分：

| 路径 | 内容 |
|---|---|
| `reframework/autorun/` | 脚本 |
| `pak_mods/practice_arena_floor.pak` | 网格地板的模型和材质 |
| `reframework/data/PracticeArena/` | 已经学到的怪物招式数据（可选） |

如果你已经用过本 mod 并且想保留自己学到的数据，解压时跳过 `reframework/data` 这一部分，否则会被覆盖。

自带数据里，锁刃龙（Arkveld）、煌雷龙（Rey Dau）、波衣龙（Uth Duna）、狱焰蛸（Nu Udra）打得最多，提示最可靠。其他怪打得少，提示会随着你打而变准：海龙（Lagiacrus）、赫猿兽（Ajarakan）、铠龙（Gravios）、怪鸟（Yian Kut-Ku）、桃毛兽王（Congalala）、雪狮子王（Blangonga）、黑蚀龙（Gore Magala）、辟兽（Doshaguma）、缠蛙（Chatacabra）、Omega Planetes，以及护龙 Arkveld / Doshaguma / Ebony Odogaron。

## 使用

1. 进游戏，接一个竞技场任务（或任何有大型怪的任务）进入地图。
2. 按 `Insert` 打开 REFramework 菜单，展开 `Script Generated UI` → `Practice Arena (dev)`。
3. 按 `F8` 进入练习模式。在 `Monsters` 里选怪，点 `SPAWN`。
4. `Move reader` 里可以开关招式预判和录制（录制默认关闭）。

默认按键：`F6` 准备，`F7` 重开，`F8` 进入 / 退出练习模式。

### 竞技场里刷不出来的怪（Zoh Shia、Jin Dahaad）

游戏不把这两只怪带到竞技场，mod 刷不出来。要练它们：接它们自己的任务，进图后**不按 `F8`**，然后

- 招式预判照常工作（它不依赖练习模式）；
- 勾选 `Monsters` 里的 `Monster cannot die`，怪的血量低于 25% 会自动回满；
- 勾选 `No fainting` 下面的第二个选项（`... also without practice mode`），猎人就不会猫车。

发布包里没有这两只怪的招式数据，要边打边学。

mod 写出的所有文件都在 `reframework/data/PracticeArena/`。菜单文字是英文，因为 REFramework 默认字体不含中文。

## 当前状态

在游戏里验证过的：平地和地板、刷怪（变体、强度、浮动、血量倍率）、重开、buff、不猫车、出界自动拉回、招式预判的学习和提示、紫色判定条、战斗录制与离线回放（回放数字与游戏内一致）。

预判的准确度，用 0.1.2 发布前最近的五场战斗（锁刃龙两场，煌雷龙、波衣龙、狱焰蛸各一场）离线统计，431 次提示里：

- 约 80% 在提示的时间段内，攻击真的碰到了猎人（包括被见切、闪避掉的）；
- 不到 1% 提示得太早，约 3% 太晚；
- 其余多数是攻击真的来了，但没碰到你站的位置。

这是在自带数据学得最多的四只怪上测的，其他怪会差一些。

已知问题和还没验证的：

- 光束没有位置判定：不管站在哪儿都会提示。
- 第一次遇到的招式没有绿色提示（还没学过），只有紫色。
- 怪物中途变招时，提前画出来的紫条和青条会消失。
- 橙色边界线是按录下的战斗里怪物实际打斗过的地面画的，边缘可能有几米误差。
- 有些怪在某些地图上刷不出来（竞技场里的 Zoh Shia 和 Jin Dahaad）：游戏接受请求但不创建。mod 会在 12 秒后放弃并把原来的怪刷回来。练这两只怪的办法见上面"竞技场里刷不出来的怪"。
- "不进练习模式也不猫车"这个选项还没有在游戏里验证。
- 完美防御、滑铲等动作的判定信号还没找全。
- 只在竞技场地图（ST401）上做过较多测试，边界线和自动拉回也只有这张地图有。
- 游戏更新（包括 2027 年的资料片）很可能让 mod 失效。

本 mod 只读写游戏运行时的内存状态，不修改存档。请只在单人离线时使用。

## 开发

| 路径 | 说明 |
|---|---|
| `reframework/autorun/practice_arena.lua` | 入口：菜单、按键、任务调度 |
| `reframework/autorun/practice_arena/` | 各模块：`flatten` 平地，`visual` 地板和场景，`spawn` 刷怪，`moves` 招式预判，`hitbox` 判定框，`hit_table` 游戏的动画数据，`shells` 飞行道具，`trace` 战斗录制，等等 |
| `tools/smoke/run_smoke.py` | 离线测试：在假的 REFramework 环境里跑全部脚本，并把录下的模拟战斗回放一遍核对 |
| `tools/replay/replay.py` | 离线回放录像，输出预判统计；`--base <另一份 autorun 目录>` 可并排对比两版逻辑 |
| `tools/deploy.ps1` | 把脚本和地板 pak 复制进游戏目录 |
| `tools/make_release.py` | 生成发布压缩包 |
| `tools/make_bounds_from_fights.py` | 从战斗录像画出场地边界 |
| `tools/blender/` | 用 Blender 生成地板模型（需要 NSACloud 的 RE Mesh Editor 插件，未包含在本仓库） |
| `recordings/` | 一场真实战斗的录像，供回放工具回归测试 |
| `data/PracticeArena/` | 已学到的招式数据快照，随发布包分发 |

离线测试和回放需要 Python 和 `lupa` 包：

```
python tools/smoke/run_smoke.py
python tools/replay/replay.py --dir recordings
```

## 致谢

- [REFramework](https://github.com/praydog/REFramework)（praydog）。
- [RE Mesh Editor](https://github.com/NSACloud/RE-Mesh-Editor) / RE Asset Library（NSACloud）：地板模型的导出和 pak 格式参考。
- 若干开源的荒野 mod（MHWS-Buffer、meal-buffet、SeikretAutoSharpening、mhwilds_overlay、CatLib 等），游戏内部类型和调用方式参考了它们的做法。

本项目与 CAPCOM 无关。Monster Hunter Wilds 是 CAPCOM 的商标。

## License

[MIT](LICENSE)

---

## English notes

**Install**: get Monster Hunter Wilds (Steam) and a REFramework nightly build that loads `pak_mods` (developed on nightly-01480). Download the zip from [Releases](../../releases) and extract it into the game folder. It holds the scripts (`reframework/autorun`), the grid floor (`pak_mods/practice_arena_floor.pak`) and, optionally, move data that was already learned (`reframework/data/PracticeArena` - skip this part to keep your own).

**Use**: enter a quest map (an arena quest works best), open the REFramework menu (`Insert`) → `Script Generated UI` → `Practice Arena (dev)`. `F8` enters / leaves practice mode, `F7` restarts the fight with a fresh monster, `F6` heals, sharpens and buffs.

**The timeline** (picture above; time runs from right to left, the white line is now): green - when to start each of your own moves; red - when the attack reaches you (dark red: a hitbox that will not come to where you stand); purple - the monster's body hitboxes are switched on, read from the game's own animation data; cyan - its projectiles (a thin line: something is made at that moment, not watched yet). Purple and cyan say when something can hit, not that it will hit you: react to the green.

**Leaving the arena** (arena map only): the orange line marks where the monster's AI works. More than 5 m outside it for 1.5 s in practice mode and you are put back in the middle (can be switched off in the menu).

**Monsters the arena cannot have** (Zoh Shia, Jin Dahaad - the game does not bring them there): take their own quest and do not press `F8`. The move reader works in any quest; tick `Monster cannot die` under `Monsters`, and the second box under `No fainting` (`... also without practice mode`, off by default) to have the faint guard without practice mode. No move data for these two is included; it is learned as you fight.

**Status**: development build. Verified in the game: flat floor, spawning (variant, strength, health multiplier), reset, buffs, no-faint guard, bringing you back into the arena, the move reader and its purple row, the fight recorder and its offline playback. In the last five fights before 0.1.2 (Arkveld twice, Rey Dau, Uth Duna, Nu Udra) about 80% of 431 cues were followed by a touch when they said, under 1% came too early, about 3% too late; most of the rest were real attacks that did not reach the hunter. Those are the four monsters the included data knows best; others are less exact until you have fought them. Known gaps: beams have no position check, a move never seen before has no green cue yet, some monsters do not appear on some maps, and game updates will likely break the mod. It only touches the running game's memory, never the save. Single-player use only.

**Fight recorder**: off by default. Playing and learning a monster's moves do not need it; it is for work on the timing logic. Tick `Record my fights` under `Move reader` to switch it on (about 0.5 MB a minute).

**Develop**: `python tools/smoke/run_smoke.py` runs every script against a fake REFramework and replays recorded fights (needs `lupa`); `python tools/replay/replay.py --dir recordings` plays a recorded fight through the move reader outside the game.
