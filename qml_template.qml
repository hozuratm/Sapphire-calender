import QtQuick 2.15
import QtQuick.Controls 2.15
//%IF_QT6 import QtQuick.Controls.Basic 2.15
import QtQuick.Layouts 1.15
import QtQuick.Dialogs 1.3
//%IF_QT6 import Qt5Compat.GraphicalEffects
import "../common"

/**
 * @brief 机场流量余额小组件（QML 版）
 *
 * 数据来源：机场订阅链接（返回 Base64 编码的 vless 节点列表）
 * - QML 原生 XMLHttpRequest 发起请求，绕过 CORS
 * - 自动解码 Base64（若已是明文则原样处理）
 * - 从节点注释中提取：已用流量 / 剩余流量 / 套餐到期
 * - 总量 = 已用 + 剩余
 * - 每 5 分钟自动刷新，失败时保留缓存并友好提示
 * - 持久化恢复上次数据，适配主题色
 */

SWidget {
    id: root

    property int globalRadius: unitRadius || 8
    property int globalMargin: 3

    // 是否启用内置圆角裁切
    globalRoundCornerEnabled: false

    // FPS显示模式
    fpsDisplayMode: SWidget.FpsDisplayMode.Never

    // ==================== 配置 ====================
    // 机场订阅链接（打开是 Base64 vless 节点列表）
    property string subUrl: "https://popcornlab.de/api/v1/miaomiao?OuO=a526e85f98feba0c24f3badca64f4c29"

    // 网络名称兜底（自动提取失败时使用，可按你的机场修改）
    property string defaultNetworkName: "iNetS"

    // 自动刷新间隔：5 分钟
    property int refreshInterval: 5 * 60 * 1000

    // 请求超时：10 秒
    property int requestTimeout: 10000

    // ==================== 备选：静态数据模式 ====================
    // 若 QML 网络请求仍被拦截，可开启静态模式：
    //   1) 手动打开订阅链接，把返回的解码文本（或 base64）粘贴到 staticPlainText
    //   2) 设 useStaticData = true
    property bool useStaticData: false
    property string staticPlainText: ""

    // ==================== 持久化：最近一次成功的流量数据（JSON 字符串） ====================
    property string persistentFlowData: ""

    // ==================== 显示状态 ====================
    property string infoNetworkName: "--"
    property string infoTrafficHtml: "--"
    property string infoUpdate: "正在获取流量数据…"
    // 最近一次成功更新时间戳（毫秒）
    property int lastFetchTs: 0
    property bool lastFetchFailed: false

    // ==================== 界面（三行，风格与 HTML 版一致） ====================
    Column {
        anchors.centerIn: parent
        spacing: 10

        // 第一行：网络名称（大号加粗）
        Text {
            text: root.infoNetworkName
            font.pixelSize: 34
            font.bold: true
            anchors.horizontalCenter: parent.horizontalCenter
        }

        // 第二行：已用 / 总量 · 到期日期（主题色高亮）
        Text {
            text: root.infoTrafficHtml
            textFormat: Text.RichText
            font.pixelSize: 18
            anchors.horizontalCenter: parent.horizontalCenter
        }

        // 第三行：更新时间（小号灰色；失败时黄色）
        Text {
            text: root.infoUpdate
            font.pixelSize: 12
            color: root.lastFetchFailed ? "#f0b429" : "#a0a0a0"
            anchors.horizontalCenter: parent.horizontalCenter
        }
    }

    // ==================== 定时器 ====================
    Timer {
        id: refreshTimer
        interval: root.refreshInterval   // 每 5 分钟刷新
        repeat: true
        running: false
        onTriggered: {
            console.log("⏰ 定时刷新流量数据")
            root.fetchData()
        }
    }

    Timer {
        id: clockTimer
        interval: 30 * 1000   // 每 30 秒刷新“X 小时前”文本
        repeat: true
        onTriggered: root.refreshRelativeTime()
    }

    // ==================== 网络请求 ====================
    function fetchData() {
        // 静态数据模式下跳过网络请求
        if (root.useStaticData && root.staticPlainText !== "") {
            console.log("📄 使用静态数据模式（不发起网络请求）")
            root.processPlain(root.staticPlainText)
            return
        }

        console.log("📡 开始请求订阅链接...")
        var xhr = new XMLHttpRequest()
        xhr.open("GET", root.subUrl)
        xhr.timeout = root.requestTimeout

        xhr.onreadystatechange = function() {
            if (xhr.readyState !== XMLHttpRequest.DONE)
                return
            if (xhr.status === 200) {
                console.log("✅ 订阅链接请求成功")
                root.processPlain(xhr.responseText)
            } else {
                console.warn("⚠️ 订阅链接返回 HTTP " + xhr.status)
                root.onFetchFailed()
            }
        }

        xhr.onerror = function() {
            console.warn("⚠️ 订阅链接请求失败（网络错误）")
            root.onFetchFailed()
        }

        xhr.ontimeout = function() {
            console.warn("⚠️ 订阅链接请求超时")
            root.onFetchFailed()
        }

        xhr.send()
    }

    // 处理订阅内容（网络响应或静态数据共用）
    function processPlain(raw) {
        var plain = root.decodeSubscription(String(raw || ""))
        var info = root.extractInfo(plain)
        if (!info.usedBytes || !info.totalBytes) {
            console.warn("⚠️ 从订阅内容中未提取到流量信息")
            root.onFetchFailed()
            return
        }
        root.lastFetchTs = Date.now()
        root.lastFetchFailed = false
        root.render(info)
        root.saveToPersist(info)
        console.log("📊 已用=" + root.formatBytes(info.usedBytes) +
                    " 总量=" + root.formatBytes(info.totalBytes) +
                    " 到期=" + info.expire + " 网络名=" + info.name)
    }

    // ==================== Base64 解码 ====================
    // 订阅内容若不含协议头（://），则按 Base64 解码
    function decodeSubscription(text) {
        var t = String(text || "").trim()
        if (t.indexOf("://") !== -1) {
            console.log("🆗 内容已是明文，跳过解码")
            return t
        }
        var decoded = ""
        try {
            decoded = root.utf8FromBinary(root.base64Decode(t))
        } catch (e) {
            console.log("⚠️ 解码失败，按原文处理: " + e)
            return t
        }
        if (decoded.indexOf("://") !== -1) {
            console.log("🔓 Base64 解码成功")
            return decoded
        }
        // 解码后仍不像代理链接，回退原文
        return t
    }

    // 标准 Base64 解码（atob 兼容实现，纯 JS，Qt5/Qt6 通用）
    function base64Decode(inputStr) {
        var keyStr = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/="
        // 去除所有非 Base64 字符（含换行）
        inputStr = inputStr.replace(/[^A-Za-z0-9\+\/\=]/g, "")
        var output = ""
        var chr1, chr2, chr3, enc1, enc2, enc3, enc4
        var i = 0
        while (i < inputStr.length) {
            enc1 = keyStr.indexOf(inputStr.charAt(i++))
            enc2 = keyStr.indexOf(inputStr.charAt(i++))
            enc3 = keyStr.indexOf(inputStr.charAt(i++))
            enc4 = keyStr.indexOf(inputStr.charAt(i++))
            chr1 = (enc1 << 2) | (enc2 >> 4)
            chr2 = ((enc2 & 15) << 4) | (enc3 >> 2)
            chr3 = ((enc3 & 3) << 6) | enc4
            output = output + String.fromCharCode(chr1)
            if (enc3 !== 64) output = output + String.fromCharCode(chr2)
            if (enc4 !== 64) output = output + String.fromCharCode(chr3)
        }
        return output
    }

    // 二进制字节串 → UTF-8 字符串（支持 1~4 字节，含 emoji 旗帜）
    function utf8FromBinary(bin) {
        var out = ""
        var i = 0
        while (i < bin.length) {
            var c = bin.charCodeAt(i++)
            if (c < 0x80) {
                out = out + String.fromCharCode(c)
            } else if (c < 0xE0) {
                var c2 = bin.charCodeAt(i++)
                out = out + String.fromCharCode(((c & 0x1F) << 6) | (c2 & 0x3F))
            } else if (c < 0xF0) {
                var c2b = bin.charCodeAt(i++)
                var c3 = bin.charCodeAt(i++)
                out = out + String.fromCharCode(((c & 0x0F) << 12) | ((c2b & 0x3F) << 6) | (c3 & 0x3F))
            } else {
                var c2c = bin.charCodeAt(i++)
                var c3c = bin.charCodeAt(i++)
                var c4 = bin.charCodeAt(i++)
                var cp = ((c & 0x07) << 18) | ((c2c & 0x3F) << 12) | ((c3c & 0x3F) << 6) | (c4 & 0x3F)
                cp -= 0x10000
                out = out + String.fromCharCode(0xD800 + (cp >> 10), 0xDC00 + (cp & 0x3FF))
            }
        }
        return out
    }

    // ==================== 信息提取 ====================
    // 从解码后的节点列表文本中提取流量信息
    function extractInfo(plain) {
        var usedBytes = 0, remainingBytes = 0, expireText = "", name = ""

        // 已用流量，如 “已用流量：28 GB”（支持 中文冒号/英文冒号）
        var mUsed = plain.match(/已用流量\s*[:：]\s*([\d.]+)\s*(GB|MB|TB|KB|B)/i)
        // 剩余流量，如 “剩余流量：43.73 GB”
        var mRem = plain.match(/剩余流量\s*[:：]\s*([\d.]+)\s*(GB|MB|TB|KB|B)/i)
        // 到期时间，如 “套餐到期：2027-02-06”
        var mExp = plain.match(/(?:套餐到期|过期时间|到期时间|expire)\s*[:：]?\s*(\d{4}-\d{2}-\d{2})/i)

        if (mUsed) usedBytes = root.parseTraffic(mUsed[1], mUsed[2])
        if (mRem) remainingBytes = root.parseTraffic(mRem[1], mRem[2])
        if (mExp) expireText = mExp[1]

        // 网络名称：站点名标题 > 域名品牌 > 兜底
        name = root.guessNetworkName(plain)

        return {
            name: name,
            usedBytes: usedBytes,
            // 总量 = 已用 + 剩余（若未识别到剩余，则退化为已用）
            totalBytes: usedBytes + remainingBytes,
            expire: expireText
        }
    }

    // “28 GB” 形式 → 字节数
    function parseTraffic(val, unit) {
        var map = { B: 1, KB: 1024, MB: 1048576, GB: 1073741824, TB: 1099511627776 }
        var u = String(unit).toUpperCase()
        return Number(val) * (map[u] || 1)
    }

    // 尝试识别网络名称
    function guessNetworkName(plain) {
        // 1) 站点名标题（部分订阅里有）
        var m = plain.match(/站点(?:名称|名)?\s*[:：]\s*([^\r\n]+)/)
        if (m) return m[1].trim()
        // 2) 从节点域名品牌推导，如 direct-us-01.inetsnode.de → inetsnode
        var dm = plain.match(/@([\w-]+(?:\.[\w-]+)+)/)
        if (dm) {
            var host = dm[1]
            var parts = host.split(".")
            if (parts.length >= 2) return parts[parts.length - 2]
            return parts[0]
        }
        return ""
    }

    // ==================== 界面渲染 ====================
    function render(info) {
        infoNetworkName = info.name ? info.name : root.defaultNetworkName
        var hex = root.accentHex()
        infoTrafficHtml = "<font color='" + hex + "'>" + root.formatBytes(info.usedBytes) +
                          "</font> / " + root.formatBytes(info.totalBytes)
        if (info.expire)
            infoTrafficHtml += " · <font color='" + hex + "'>" + info.expire + "</font>"
        root.refreshRelativeTime()
    }

    // 更新时间行：显示“更新于 X 小时前”
    function refreshRelativeTime() {
        if (root.lastFetchFailed)
            return
        if (root.lastFetchTs <= 0) {
            infoUpdate = "正在获取流量数据…"
            return
        }
        infoUpdate = "更新于 " + root.timeAgo(root.lastFetchTs)
    }

    function timeAgo(ts) {
        if (ts <= 0) return ""
        var diff = Math.floor((Date.now() - ts) / 1000)
        if (diff < 60) return "刚刚"
        if (diff < 3600) return Math.floor(diff / 60) + " 分钟前"
        var h = Math.floor(diff / 3600)
        if (h < 24) return h + " 小时前"
        return Math.floor(h / 24) + " 天前"
    }

    function formatBytes(bytes) {
        if (!bytes) return "--"
        var units = ["B", "KB", "MB", "GB", "TB"]
        var i = 0
        var v = Number(bytes)
        while (v >= 1024 && i < units.length - 1) {
            v /= 1024
            i++
        }
        var s = v >= 100 ? v.toFixed(0) : v.toFixed(1).replace(/\.0$/, "")
        return s + units[i]
    }

    // 主题色 → #rrggbb，用于 rich text 高亮
    function accentHex() {
        var c = root.styleThemeColor
        if (!c || c.r === undefined) return "#007acc"
        function h(v) {
            var x = Math.round(v * 255).toString(16)
            return x.length === 1 ? "0" + x : x
        }
        return "#" + h(c.r) + h(c.g) + h(c.b)
    }

    // 网络请求失败：友好提示（保留缓存）
    function onFetchFailed() {
        lastFetchFailed = true
        if (lastFetchTs <= 0) {
            // 从未获取成功
            infoNetworkName = "无法获取流量"
            infoTrafficHtml = "--"
            infoUpdate = "请求失败，每 " + (root.refreshInterval / 60000) + " 分钟自动重试"
        } else {
            // 有缓存数据：保留显示，只提示出错
            infoUpdate = "请求失败 · 上次更新 " + root.timeAgo(root.lastFetchTs)
        }
    }

    // ==================== 持久化 ====================
    function saveToPersist(info) {
        persistentFlowData = JSON.stringify({
            name: info.name,
            usedBytes: info.usedBytes,
            totalBytes: info.totalBytes,
            expire: info.expire,
            fetchTs: root.lastFetchTs
        })
    }

    function restoreFromPersisted() {
        if (!persistentFlowData)
            return
        var obj
        try {
            obj = JSON.parse(persistentFlowData)
        } catch (e) {
            return
        }
        if (obj && obj.usedBytes) {
            root.lastFetchTs = obj.fetchTs || 0
            root.render(obj)
            console.log("📥 已恢复缓存数据")
        }
    }

    onPersistentFlowDataChanged: {
        root.restoreFromPersisted()
    }

    // 组件创建完成：注册持久化属性并启动请求
    Component.onCompleted: {
        console.log("✈️ 机场流量小组件创建完成，注册持久化属性")
        registerPersistentProperty("persistentFlowData", "")
        // 若有缓存先恢复显示
        restoreFromPersisted()
        // 启动自动刷新
        refreshTimer.running = true
        clockTimer.running = true
        // 首次获取
        fetchData()
    }
}
