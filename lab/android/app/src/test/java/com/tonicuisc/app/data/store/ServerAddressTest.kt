package com.tonicuisc.app.data.store

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** 服务器地址规范化（对标 iOS `ServerAddress`）：纯 JVM 逻辑，不需要 Android 环境。 */
class ServerAddressTest {

    @Test
    fun `局域网默认 http 公网默认 https`() {
        assertEquals("http://192.168.1.10:8000", ServerAddress.normalize("192.168.1.10:8000"))
        assertEquals("http://localhost:8000", ServerAddress.normalize("localhost:8000"))
        assertEquals("https://example.com", ServerAddress.normalize("example.com"))
    }

    @Test
    fun `去掉尾部斜杠和查询串`() {
        assertEquals("http://nas:8000", ServerAddress.normalize("http://nas:8000/"))
        assertEquals("https://example.com/tonic", ServerAddress.normalize("https://example.com/tonic/?a=1#b"))
    }

    @Test
    fun `非法输入返回 null`() {
        assertNull(ServerAddress.normalize(""))
        assertNull(ServerAddress.normalize("   "))
        assertNull(ServerAddress.normalize("has space"))
    }

    @Test
    fun `展示时去掉协议头`() {
        assertEquals("192.168.1.10:8000", ServerAddress.display("http://192.168.1.10:8000"))
        assertEquals("example.com", ServerAddress.display("https://example.com/"))
    }

    @Test
    fun `本机与局域网判定`() {
        assertTrue(ServerAddress.isLocalHost("localhost"))
        assertTrue(ServerAddress.isLocalHost("192.168.1.10"))
        assertTrue(ServerAddress.isLocalHost("10.0.0.2"))
        assertTrue(ServerAddress.isLocalHost("nas"))
        assertFalse(ServerAddress.isLocalHost("example.com"))
        assertFalse(ServerAddress.isLocalHost("8.8.8.8"))
    }
}
