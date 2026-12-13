package cjpm.watcher

import std.env.getTempDirectory
import std.fs.*
import std.unittest.*
import std.unittest.testmacro.*

@When[os == "Linux"]
@Test
func takeDrainsMultipleInotifyBuffers(): Unit {
    let directory = Directory.createTemp(getTempDirectory())
    try {
        let flag = directory.join("last.cjo.flag").toString()
        let events = CjoPublicationEvents([flag])
        try {
            // Alternate names to prevent coalescing. Each record consumes at least 32 bytes.
            for (_ in 0..257) {
                File.writeTo(directory.join("first"), [1u8])
                File.writeTo(directory.join("second"), [1u8])
            }
            File.writeTo(flag, [1u8])
            @Assert(events.take().contains(flag))
            @Assert(events.take().isEmpty())
        } finally {
            events.close()
        }
    } finally {
        remove(directory, recursive: true)
    }
}
