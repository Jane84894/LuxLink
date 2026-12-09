# 仅使用内置屏 / Built-in display only

在「屏幕与拓扑 → 信号输入源」或顶部菜单的「输入源」组件点「仅使用内置屏」。它把外屏暂时移出 macOS 的活动桌面，不拔线、不发送关机指令、不更改显示器输入。再点「恢复外接屏」；如果刚换过信号源，先在显示器上切回 Mac。

Use **Use Built-in Display Only** under the input source section in Display & Topology, or in the menu bar's Input Source widget. This removes the external displays from the active Mac desktop without powering them off or switching their inputs. Switch your monitor back to its Mac input before choosing **Restore External Displays**.

- 内置屏必须已经启用；镜像时不可用。不会自动断开重新出现的显示器。
- Requires an active built-in display and an extended (not mirrored) desktop. Reappearing displays are not disconnected automatically.
- 这是应用级临时配置，依赖 macOS 未公开接口，不是 DDC。如果恢复失败，先切回 Mac 输入源，再点恢复；若仍找不到外屏，重新连接外屏。
- This uses an undocumented macOS API and app-scoped changes, not DDC. If restoration fails, switch back to the Mac input and retry; reconnect the cable if it is still missing.
- DDC VCP 0x60 是否能持续读到当前输入，取决于显示器和连接链路。未响应不代表已切换，不启用自动断开。
- Whether VCP 0x60 can report the current input after switching depends on the display and connection. An absent reply is not proof of a switch; it does not trigger disconnection.

## 手动验收 / Manual check

1. 保持 MacBook 开盖，关闭镜像。在两块屏上各放一个普通窗口。
2. 点击「仅使用内置屏」；在 macOS 显示器设置中确认外屏不在活动布局，检查外屏原窗口能从内置屏找到。
3. 用显示器菜单切到另一个信号源并切回，再点击「恢复外接屏」。确认外屏恢复、内置屏从未被禁用。
4. 若要验证 DDC 在非活动输入时是否还报告真实来源，应在没有启用「仅使用内置屏」的另一轮测试中，用显示器菜单切源，在内置屏按切换前后各运行一次 `luxlink status`。
