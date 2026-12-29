package com.smartisan.music.online

import android.util.Base64
import java.math.BigInteger
import java.security.KeyFactory
import java.security.interfaces.RSAPublicKey
import java.security.spec.X509EncodedKeySpec
import javax.crypto.Cipher
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.SecretKeySpec
import kotlin.random.Random

/**
 * 网易云 weapi 请求体加密，在设备本地完成，不依赖任何中转服务。
 *
 * 算法与官方 Web 客户端一致：
 * 1. `params` = AES-CBC(json, presetKey) 再做一次 AES-CBC(结果, 随机 secretKey)；
 * 2. `encSecKey` = RSA 无填充加密（secretKey 反转后求 modPow，输出定长 256 位十六进制）。
 *
 * 常量取自网易云 Web 客户端的公开实现（iv / presetKey / 公钥均为固定值）。
 */
internal object NetEaseWeapi {
    private const val Iv = "0102030405060708"
    private const val PresetKey = "0CoJUm6Qyw8W8jud"
    private const val Base62 = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
    private const val PublicKeyBase64 =
        "MIGfMA0GCSqGSIb3DQEBAQUAA4GNADCBiQKBgQDgtQn2JZ34ZC28NWYpAUd98iZ37BUrX/aKzmFbt7cl" +
            "FSs6sXqHauqKWqdtLkF2KexO40H1YTX8z2lSgBBOAxLsvaklV8k4cBFK9snQXE9/DDaFt6Rr7iVZMldczh" +
            "C0JNgTz+SHXT6CBHuX3e9SdB1Ua44oncaTWz7OBGLbCiK45wIDAQAB"

    /** 返回 `params` 与 `encSecKey`，两者都需要作为表单字段提交。 */
    fun encrypt(json: String): Pair<String, String> {
        val secretKey = buildString {
            repeat(16) { append(Base62[Random.nextInt(Base62.length)]) }
        }
        val params = aesCbc(aesCbc(json, PresetKey), secretKey)
        return params to rsaNoPadding(secretKey.reversed())
    }

    private fun aesCbc(text: String, key: String): String {
        val cipher = Cipher.getInstance("AES/CBC/PKCS5Padding")
        cipher.init(
            Cipher.ENCRYPT_MODE,
            SecretKeySpec(key.toByteArray(Charsets.UTF_8), "AES"),
            IvParameterSpec(Iv.toByteArray(Charsets.UTF_8)),
        )
        val encrypted = cipher.doFinal(text.toByteArray(Charsets.UTF_8))
        return Base64.encodeToString(encrypted, Base64.NO_WRAP)
    }

    /**
     * Node 端 forge 的 `encrypt(str, 'NONE')` 等价实现：明文按字节逆序后做裸 RSA，
     * 结果左补零到 128 字节（256 个十六进制字符）。
     */
    private fun rsaNoPadding(reversedKey: String): String {
        val spec = X509EncodedKeySpec(Base64.decode(PublicKeyBase64, Base64.NO_WRAP))
        val publicKey = KeyFactory.getInstance("RSA").generatePublic(spec) as RSAPublicKey
        val message = BigInteger(1, reversedKey.toByteArray(Charsets.UTF_8))
        val encrypted = message.modPow(publicKey.publicExponent, publicKey.modulus).toByteArray()
        val hex = buildString(encrypted.size * 2) {
            encrypted.forEach { byte ->
                val value = byte.toInt() and 0xFF
                append(HexDigits[value ushr 4])
                append(HexDigits[value and 0x0F])
            }
        }
        return if (hex.length >= 256) hex.takeLast(256) else hex.padStart(256, '0')
    }

    private const val HexDigits = "0123456789abcdef"
}
