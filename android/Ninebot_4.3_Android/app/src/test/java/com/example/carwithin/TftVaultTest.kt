package com.example.carwithin

import org.junit.Assert.*
import org.junit.Test
import org.junit.Assume.assumeNotNull
import java.io.File

class TftVaultTest {
    @Test fun nativeFirmwareMatrix() {
        val path=System.getenv("N3_AUDIT_CURRENT")
        assumeNotNull(path,System.getenv("N3_AUDIT_NATIVE"))
        val build=checkNotNull(File(checkNotNull(path)).parentFile?.parentFile)
        val seen=mutableSetOf<String>()
        var qemu=0
        var valid=0
        fun reject(data:ByteArray,stock:Boolean=false) {
            val failure=runCatching { PackageInfo.inspect(data,stock) }.exceptionOrNull()
            assertTrue("Missing correct refusal",failure is IllegalArgumentException)
        }
        for(file in build.walkTopDown().filter { it.isFile && it.extension in setOf("bin","sim") }) {
            val simulator=file.name.contains("qemu",true)
            if(!simulator && !file.name.contains("SAFE-SLOT")) continue
            val data=file.readBytes()
            val sha=digest(data,"SHA-256").hex()
            if(!seen.add(sha)) continue
            if(simulator) {
                reject(data)
                reject(data,true)
                qemu++
            } else {
                val info=PackageInfo.inspect(data,false)
                assertTrue(info.count>0)
                assertEquals(sha,info.sha)
                assertEquals(sha,digest(data,"SHA-256").hex())
                reject(data,true)
                valid++
            }
        }
        assertTrue(qemu>=27)
        assertTrue(valid>=14)
        val stock=File(checkNotNull(System.getenv("N3_AUDIT_STOCK")))
        val data=stock.readBytes()
        assertTrue(PackageInfo.inspect(data,true).stock)
        reject(data)
        reject(data.copyOf(data.size-8))
        for(i in listOf(0,128,data.size/2,data.lastIndex)) {
            reject(data.copyOf().apply { this[i]=(this[i].u() xor 1).toByte() })
        }
        val full=checkNotNull(stock.parentFile).listFiles()!!.filter { it.extension in setOf("bin","sim") && it.length()>16000000 }
        assertTrue(full.size>=2)
        for(file in full) reject(file.readBytes())
        println("native matrix: simulator=$qemu custom=$valid full=${full.size} stock=1 corrupted=5")
    }
}
