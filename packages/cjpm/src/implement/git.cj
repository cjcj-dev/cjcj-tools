// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.collection.*
import std.env.getVariable
import std.fs.*
import cjpm.util.tr
import cjpm.config.*

public class GitCli {
    func clearMismatchedCheckout(path: Path, url: String, commit: String): Bool {
        let (ok, origin, _) = execWithOutput("git", ArrayList<String>([
            "--git-dir=${path.join(".git")}", "config", "--local", "--get", "remote.origin.url"
        ]))
        if (!ok) {
            eprintln(tr("Error: cannot read the origin of Git cache '${path}'",
                "错误：无法读取 Git 缓存 '${path}' 的 origin"))
            return false
        }
        if (origin.trimAscii() == url) {
            let head = resolvedCommit(path.toString()) ?? return false
            if (head == commit.toAsciiLower()) {
                return true
            }
        }
        return deleteDirectory(path.toString())
    }

    func resolvedCommit(path: String): ?String {
        let (ok, output, _) = execWithOutput("git", ArrayList<String>([
            "--git-dir=${Path(path).join(".git")}", "rev-parse", "HEAD"
        ]))
        return if (ok) { Some(output.trimAscii()) } else { None }
    }

    private static let DEFAULT_SSH_COMMAND = "ssh -o ConnectTimeout=5 -o BatchMode=yes -o StrictHostKeyChecking=ask"

    // One GitCli per dependency. A pinned commit skips the lookup and inherits Git's SSH configuration.
    private var useDefaultSSH = false

    private func gitEnvironment(): EnvironmentBuilder {
        let env = EnvironmentBuilder()
        env.replace("GIT_TERMINAL_PROMPT", "0")
        if (useDefaultSSH) {
            env.replace("GIT_SSH_COMMAND", DEFAULT_SSH_COMMAND)
        }
        return env
    }

    func getRemoteRef(url: String, ref: String, peel!: Bool = false): ?String {
        useDefaultSSH = getVariable("GIT_SSH_COMMAND").isNone()
        let args = ArrayList<String>(["ls-remote", "--", url, ref])
        let peeledRef = "${ref}^{}"
        if (peel) {
            args.add(peeledRef)
        }
        let result = execWithOutput("git", args,
            timeout: Duration.second * 30, envBuilder: gitEnvironment())
        let (success, outInfo, _) = result
        if (!success) {
            let (_, _, errInfo) = result
            eprintln(tr("Error invoking git:", "调用 git 出错："))
            eprintln(errInfo + outInfo)
            return None
        }

        var direct: ?String = None
        var peeled: ?String = None
        for (rawLine in outInfo.split("\n")) {
            let line = rawLine.trimAscii()
            if (line.isEmpty()) { continue }
            var parts = line.split("\t")
            if (parts.size < 2) {
                let words = ArrayList<String>()
                for (word in line.split(" ")) {
                    let trimmed = word.trimAscii()
                    if (!trimmed.isEmpty()) { words.add(trimmed) }
                }
                if (words.size < 2) { continue }
                parts = [words[0], words[1]]
            }
            let oid = parts[0].trimAscii()
            let name = parts[1].trimAscii()
            if (peel && name == peeledRef) {
                peeled = Some(oid)
            } else if (name == ref) {
                direct = Some(oid)
            }
        }

        return peeled ?? direct
    }

    public func clone(url: String, targetDir: String, hash: String): Bool {
        let env = gitEnvironment()
        env.replace("GIT_DIR", Path(targetDir).join(".git").toString())
        env.replace("GIT_WORK_TREE", targetDir)

        // same as `git clone` but allows to fetch by commit hash
        let commands = [
            ["init"], ["remote", "add", "--no-tags", "origin", url],
            ["fetch", "--depth=1", "--", "origin", hash], ["checkout", "--force", hash, "--"]
        ]
        for (command in commands) {
            if (let Some(error) <- execAndGetError(command, env)) {
                eprintln(tr("Error invoking git:", "调用 git 出错："))
                eprintln(error)
                return false
            }
        }
        return true
    }

    // Returns Some on failure.
    func execAndGetError(command: Array<String>, env: EnvironmentBuilder): ?String {
        let arguments = ArrayList<String>(command)
        let (success, outInfo, errInfo) = execWithOutput("git", arguments, envBuilder: env)
        if (success) {
            return Option.None
        } else {
            return errInfo + outInfo
        }
    }

    func isValidRef(name: String, namespace: String): Bool {
        if (name.isEmpty() || name.startsWith("-")) {
            return false
        }
        let (valid, _, _) = execWithOutput("git", ArrayList<String>(["check-ref-format", "refs/${namespace}/${name}"]))
        return valid
    }

    func getCommitHashFromName(url: String, branch: ?String, tag: ?String): ?String {
        let (display, fullRef, peel) = if (let Some(b) <- branch) {
            if (!isValidRef(b, "heads")) {
                eprintln(tr("Error: invalid Git branch or tag name", "错误：无效的 Git 分支名或标签名"))
                return None
            }
            (b, "refs/heads/${b}", false)
        } else if (let Some(t) <- tag) {
            if (!isValidRef(t, "tags")) {
                eprintln(tr("Error: invalid Git branch or tag name", "错误：无效的 Git 分支名或标签名"))
                return None
            }
            (t, "refs/tags/${t}", true)
        } else {
            ("HEAD", "HEAD", false)
        }
        let hash = getRemoteRef(url, fullRef, peel: peel)
        if (hash.isNone()) {
            eprintln(tr("Error: reference '${display}' not found in git repository with url: ${url}",
                "错误：在 git 仓库 ${url} 中找不到引用 '${display}'"))
        }
        return hash
    }

    public func isAvailable(): Bool {
        let (success, _, _) = execWithOutput(WHICH, ArrayList<String>(["git"]))
        return success
    }
}

func getGitStoragePath(): Path {
    return Path(FINAL_CJPM_CONFIG_INFO.repository[REPO_CACHE_NAME].path).join("git")
}

func prepareGitCachePath(storage: Path, name: String, commit: String, url: String): ?String {
    if (!isFullGitCommit(commit)) {
        eprintln(tr("Error: expected a full Git commit ID (40 or 64 hexadecimal digits)",
            "错误：需要完整的 Git 提交 ID（40 或 64 位十六进制数字）"))
        return None
    }
    try {
        let parent = storage.join(name)
        let original = parent.join(commit)
        let path = if (exists(original)) { original } else { parent.join(commit.toAsciiLower()) }
        if (!exists(path.parent)) {
            return path.toString()
        }
        let root = canonicalize(storage).toString() + PATH_SPLIT_CHAR
        for (part in [path.parent, path]) {
            if (exists(part) && !canonicalize(part).toString().startsWith(root)) {
                eprintln(tr("Error: Git dependency path is outside the cache directory",
                    "错误：Git 依赖路径位于缓存目录之外"))
                return None
            }
        }
        if (directoryExists(path.toString()) && !GitCli().clearMismatchedCheckout(path, url, commit)) {
            return None
        }
        return path.toString()
    } catch (e: FSException) {
        eprintln(tr("Error checking Git cache: ${e.message}", "检查 Git 缓存出错：${e.message}"))
        return None
    }
}

public func downloadGitDep(name: String, v: DepInfo): ?(String, String, Bool) {
    let gitStoragePath = getGitStoragePath()
    let git = GitCli()

    if (!git.isAvailable()) {
        eprintln(tr("Error: git is not available. Please install it or make it available through $PATH.",
            "错误：git 不可用。请安装 git，或确保可以通过 $PATH 找到它。"))
        return None
    }

    let url = v.git ?? return None
    if (!checkGitSource(url)) {
        eprintln(tr("Error: invalid remote url: '${url}'", "错误：无效的远程 URL：'${url}'"))
        return None
    }
    let targetCommit = v.commitId ?? git.getCommitHashFromName(url, v.branch, v.tag) ?? return None
    let dependencyPath = prepareGitCachePath(gitStoragePath, swapOrgName(name), targetCommit, url) ?? return None
    if (directoryExists(dependencyPath)) {
        return (dependencyPath, targetCommit.toAsciiLower(), false)
    } else {
        try {
            Directory.create(dependencyPath, recursive: true)
        } catch (e: FSException) {
            eprintln(tr("Error while working with cjpm shared directory(`${gitStoragePath}`): ${e.message}",
                "访问 cjpm 共享目录（`${gitStoragePath}`）出错：${e.message}"))
        }

        let result = git.clone(url, dependencyPath, targetCommit)
        if (result) {
            let resolved = git.resolvedCommit(dependencyPath) ?? return None
            return checkGitWorkspace(url, dependencyPath, resolved, gitStoragePath)
        }

        deleteDirectory(dependencyPath)
        return None
    }
}
