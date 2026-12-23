# Ruby 的 Coda 插件源

插件源链接（Coda 设置 → 插件 → 添加插件源）：
https://cdn.jsdelivr.net/gh/XxJan28/coda-swipe-build@main/plugin/index.json

## 网易云音乐 1.1.1-ruby

基于 meizi 源（meizijiu-18/coda-plugins）网易云音乐 1.1.0 改版，
经用户同意解包修改。唯一功能改动：`getPersonalFm({mode})` 接受
私人漫游模式参数，透传到网易云 `/v1/radio/get`
（DEFAULT/FAMILIAR/EXPLORE，以及 SCENE_RCMD + subMode 场景代码，
场景代码核实自 XuMP 开源实现）。未知模式或请求失败退化默认漫游。
源码在 `src/`，`netease.codaplugin` 为打包产物（stored zip）。
