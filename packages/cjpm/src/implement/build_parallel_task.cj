// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.implement

import std.collection.*
import std.convert.*
import std.deriving.Derive

import stdx.serialization.serialization.*

import cjpm.config.*
import cjpm.util.*

@Derive[Hashable, Equatable]
public enum TaskId <: Serializable<TaskId> & ToString {
    // fullname, sourceSetDir
    | ReadPackageSource(String, String)
    // Serialized Compile/Link task ID: one option input per actual invocation.
    | ReadCompilerOptions(String)
    // fullName, target, debug, mock, outputType, sourceSetDir - Compile task (produces .cjo or .o depending on outputType)
    | Compile(String, String, Bool, Bool, OutputType, String)
    // fullName, target, debug, mock, outputType, sourceSetDir - Link task (links .o files into final binary)
    | Link(String, String, Bool, Bool, OutputType, String)
    // fullName, target, debug, mock, sourceSetDir - Monitor task that watches for .cjo file
    | Monitor(String, String, Bool, Bool, String)
    | Generated(UInt64)
    | BuildScriptCompile
    | Unknown(String)

    public func toString(): String {
        match (this) {
            case ReadPackageSource(fullName, sourceSetDir) => "read~${fullName}|${sourceSetDir}"
            case ReadCompilerOptions(invocation) => "options~${invocation}"
            case Compile(fullName, target, debug, mock, outputType, sourceSetDir) => "compile~${fullName}|${target}|${debug}|${mock}|${outputType}|${sourceSetDir}"
            case Link(fullName, target, debug, mock, outputType, sourceSetDir) => "link~${fullName}|${target}|${debug}|${mock}|${outputType}|${sourceSetDir}"
            case Monitor(fullName, target, debug, mock, sourceSetDir) => "monitor~${fullName}|${target}|${debug}|${mock}|${sourceSetDir}"
            case Generated(i) => "${i}~"
            case BuildScriptCompile => "build-script~"
            case Unknown(s) => s
        }
    }

    public prop isMonitor: Bool {
        get() {
            match (this) {
                case Monitor(_, _, _, _, _) => true
                case _ => false
            }
        }
    }

    public prop isGenerated: Bool {
        get() {
            match (this) {
                case Generated(_) => true
                case _ => false
            }
        }
    }

    public prop isDerived: Bool {
        get() {
            isMonitor || isGenerated
        }
    }

    public prop hasTypeInfo: Bool {
        get() {
            match (this) {
                case Compile(_, _, _, _, _, _) => true
                case Monitor(_, _, _, _, _) => true
                // For a split build, Compile publishes the CJO before Link runs.
                case Link(_, _, _, _, _, _) => false
                case _ => false
            }
        }
    }

    public func serialize(): DataModel {
        match (this) {
            case Generated(_) => throw Exception("Generated task IDs should not be serialized")
            case _ => DataModelString(this.toString())
        }
    }

    static func fromString(value: String): TaskId {
        let parts = value.split("~", 2, removeEmpty: false)
        if (parts.size != 2 || parts[0].isEmpty()) { throw DataModelException("Missing task ID tag or separator") }

        // Legacy entries omit the directory. When present it owns the
        // entire remainder, including any further '|' or '~' characters.
        func fields(required: Int64): Array<String> {
            let values = parts[1].split("|", required + 1, removeEmpty: false)
            // An unset native target is encoded as an empty field.
            if (values.size < required || values[0].isEmpty()) {
                throw DataModelException("Missing field in ${parts[0]} task ID")
            }
            values
        }
        func flag(text: String): Bool {
            Bool.tryParse(text) ?? throw DataModelException("Invalid flag in ${parts[0]} task ID")
        }

        match (parts[0]) {
            case "read" =>
                let values = fields(1)
                TaskId.ReadPackageSource(values[0], values.get(1) ?? "")
            // Older package-wide option IDs remain readable but do not match
            // the new invocation-specific IDs, so their dependents rebuild.
            case "options" =>
                if (parts[1].isEmpty()) { throw DataModelException("Missing compiler options task ID") }
                TaskId.ReadCompilerOptions(parts[1])
            case "compile" | "link" =>
                let values = fields(5)
                let debug = flag(values[2])
                let mock = flag(values[3])
                let output = OutputType.fromString(values[4])
                let dir = values.get(5) ?? ""
                if (parts[0] == "compile") {
                    TaskId.Compile(values[0], values[1], debug, mock, output, dir)
                } else {
                    TaskId.Link(values[0], values[1], debug, mock, output, dir)
                }
            case "build-script" => TaskId.BuildScriptCompile
            case "monitor" =>
                let values = fields(4)
                TaskId.Monitor(values[0], values[1], flag(values[2]), flag(values[3]), values.get(4) ?? "")
            case _ => Unknown(value)
        }
    }

    public static func deserialize(dm: DataModel): TaskId {
        let dmstr = match (dm) {
            case dmstr: DataModelString => dmstr
            case _ => throw DataModelException("this data is not DataModelString")
        }
        fromString(dmstr.getValue())
    }
}

class TaskContext {
    private var finalizedChecker: () -> Unit = { => }
    private var idCounter: UInt64 = 0

    public TaskContext(
        let taskGraphBuilder!: DAGBuilder<TaskId, Unit>,
        let taskStorage!: HashMap<TaskId, ErasedTask>
    ) { }

    public func setFinalizedChecker(checkFn: () -> Unit): Unit {
        this.finalizedChecker = checkFn
    }

    public func freshId(): TaskId {
        let result = idCounter
        idCounter += 1
        return TaskId.Generated(result)
    }

    public func checkFinalized(): Unit {
        finalizedChecker()
    }

    func createTask<R>(id!: TaskId, dependencies!: Array<TaskId>, comp!: () -> R, cache!: ?IncrementalCache = None,
        validateCached!: (R) -> Bool = { _ => true }): Task<R>
        where R <: SerializableIncData<R>
    {
        checkFinalized()
        taskGraphBuilder.add(id, incoming: dependencies, data: ())
        let out = Task(id, cache, this, comp, validateCached)
        taskStorage.add(id, out)
        out
    }
}

abstract class ErasedTask {
    var _value: Option<IncData> = None
    var logFiles: ?(String, String) = None

    ErasedTask(
        let id: TaskId,
        let cache: ?IncrementalCache
    ) { }

    public prop isPersistent: Bool {
        get() {
            cache.isSome()
        }
    }

    protected func compute(): Unit
    protected func asDataModel(): DataModel
    protected func tryComputedHash(): ?Hash
    protected func computedHash(): Hash
    protected func readValidCachedValue(): Bool
}

class Task<T> <: ErasedTask where T <: SerializableIncData<T> {
    private let computation: () -> T
    private let context: TaskContext
    private let validateCached: (T) -> Bool

    init(id: TaskId, cache: ?IncrementalCache, context: TaskContext, comp: () -> T, validateCached: (T) -> Bool) {
        super(id, cache)
        this.computation = comp
        this.context = context
        this.validateCached = validateCached
    }

    mut prop value: Option<T> {
        get() {
            if (let Some(incData) <- _value) {
                match (incData) {
                    case v: T => v
                    case _ => throw DataMistypeException(id)
                }
            } else {
                Option<T>.None
            }
        }
        set(newval) {
            if (let Some(v) <- newval) {
                this._value = v
            } else { this._value = None }
        }
    }

    protected func tryComputedHash(): ?Hash {
        let result = value ?? throw NotComputedInputException(id)
        try { result.incHash() } catch (_: Exception) { throw NotComputedInputException(id) }
    }

    protected func computedHash(): Hash {
        tryComputedHash() ?? throw MissingArtifactException(id)
    }

    protected func asDataModel(): DataModel {
        let result = value ?? throw NotComputedInputException(id)
        try { result.serialize() } catch (_: Exception) { throw NotComputedInputException(id) }
    }

    protected func compute(): Unit {
        if (this.value.isNone()) {
            this.value = try {
                computation()
            } catch (e: Exception) {
                throw TaskComputeException(id, e)
            }
        }
    }

    protected func readValidCachedValue(): Bool {
        let stored = cache ?? return false
        let data = stored.readValue(id) ?? return false
        try {
            let result = T.deserialize(data)
            if (validateCached(result) && let Some(hash) <- stored.readOutputHash(id) && result.incHash() == hash) {
                value = result
                return true
            }
        } catch (_: Exception) {
            // An unreadable cache entry must be recomputed.
        }
        false
    }

    public func map<U>(transform: (T) -> U): Task<U> where U <: SerializableIncData<U> {
        context.createTask(
            id: context.freshId(),
            dependencies: [id],
            comp: { => transform(value ?? throw NotComputedInputException(id)) },
            cache: None
        )
    }
}

abstract class IncrementalEngineException <: Exception {
    IncrementalEngineException(msg: String) { super(msg) }
}

class TaskNotFoundException <: IncrementalEngineException {
    TaskNotFoundException(id: TaskId) {
        super("Couldn't find task with id `${id}`")
    }
}

class FinalizedBuildException <: IncrementalEngineException {
    FinalizedBuildException() {
        super("IncrementalEngine object is finalized and cannot be changed")
    }
}

private class DataMistypeException <: IncrementalEngineException {
    DataMistypeException(id: TaskId) {
        super("Task `${id}` stores the value of wrong type")
    }
}

private class NotComputedInputException <: IncrementalEngineException {
    NotComputedInputException(id: TaskId) {
        super("Tried to get value from task `${id}` before calling `engine.execute()`")
    }
}

private class MissingArtifactException <: IncrementalEngineException {
    MissingArtifactException(id: TaskId) {
        super("Task `${id}` was executed, but artifact didn't get produced or got missing")
    }
}

private class TaskComputeException <: IncrementalEngineException {
    TaskComputeException(id: TaskId, error: Exception) {
        super("Task `${id}` threw an exception:\n${error}")
    }
}
