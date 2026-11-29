// Link against the built cjpm.config package. Run each case in a fresh empty
// directory. The private-root case needs CAP_SYS_CHROOT in the test process.
package absolute_path_test

import cjpm.config.getAbsolutePath
import std.fs.{FileInfo, exists}

foreign func chroot(path: CString): Int32

main(args: Array<String>): Int64 {
    if (args.size != 2) { return 2 }
    match (args[0]) {
        case "private-root" =>
            try (root = unsafe { LibC.mallocCString(".").asResource() }) {
                if (unsafe { chroot(root.value) } != 0) { return 3 }
            }
            if (exists("/proc")) { return 3 }
        case "host" => ()
        case _ => return 2
    }
    if (exists("target")) { return 4 }
    try {
        let (path, ok) = getAbsolutePath("./target")
        println("path=${path} ok=${ok}")
        if (ok && path == args[1] && FileInfo("target").isDirectory()) { return 0 }
        return 5
    } catch (e: Exception) {
        eprintln(e.toString())
        return 7
    }
}
