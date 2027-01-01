// Copyright (c) Huawei Technologies Co., Ltd. 2025. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

package cjpm.config

import std.collection.*
import std.deriving.*
import std.fs.*
import std.regex.Regex

import cjpm.util.*
import cjpm.toml.*

// Parsing multiplatform configuration from `cjpm.toml`
public struct Node<T> {
    Node(
        public let value: T,
        public let loc: Location
    ) { }

    public func map<G>(transform: (T) -> G): Node<G> {
        Node(transform(value), loc)
    }

    public func apply<G, E>(transform: (T) -> Result<G, E>): Result<Node<G>, E> {
        match (transform(value)) {
            case Ok(v) => Ok(Node(v, loc))
            case Err(e) => Err(e)
        }
    }
}

public struct Location <: ToString {
    private let _string: String
    Location(
        private let filename: String,
        private let field: Array<String>
    ) {
        _string = "${filename}:${field |> collectString(delimiter: ".")}"
    }

    func enter(name: String): Location {
        Location(filename, field |> concat([name]) |> collectArray)
    }

    public func toString(): String {
        _string
    }
}

public struct ParseContext<T> where T <: ConfigObject<T> {
    ParseContext(
        let location: Location
    ) { }

    func getContext<U>(name: String): ParseContext<U> where U <: ConfigObject<U> {
        ParseContext<U>(location.enter(name))
    }
}

extend <T> ParseContext<?T> where T <: ConfigObject<T> {
    public func underlying(): ParseContext<T> {
        ParseContext<T>(location)
    }
}

extend <T> ParseContext<T> where T <: ConfigTable<T> {

    private static func checkNotEmpty<U>(ctx: ParseContext<U>, tv: ?TomlValue): Result<?TomlValue, Array<CJMPError>> where U <: ConfigObject<U> {
        let typename = U.typename()
        match (tv) {
            case None where !U.isOptional() => Err([MissingFieldError(ctx.location, typename)])
            case _ => Ok(tv)
        }
    }

    public func parseFieldOrDefault<U>(tobj: TomlObject, name: String, default: () -> U): Result<Node<U>, Array<CJMPError>> where U <: ConfigObject<U> {
        let tv = tobj.get(name)
        let ctx = getContext<U>(name)
        let res: Result<U, Array<CJMPError>> = match (tv) {
            case None => Ok(default())
            case _ => U.parse(ctx, tv)
        }
        res.map { it => Node(it, ctx.location) }
    }

    public func parseField<U>(tobj: TomlObject, name: String): Result<Node<U>, Array<CJMPError>> where U <: ConfigObject<U> {
        let tv = tobj.get(name)
        let ctx = getContext<U>(name)
        checkNotEmpty(ctx, tv).flatMap { tv =>
            U.parse(ctx, tv).map { it => Node(it, ctx.location) }
        }
    }

}

sealed interface ConfigObject<T> where T <: ConfigObject<T> {
    static func isOptional(): Bool
    static func typename(): String
    static func parse(ctx: ParseContext<T>, tv: ?TomlValue): Result<T, Array<CJMPError>>
}

sealed interface ConfigString<T> <: ConfigObject<T> where T <: ConfigString<T> {
    static func isOptional(): Bool {
        false
    }
    static func typename(): String {
        "string"
    }
    static func parse(ctx: ParseContext<T>, tv: ?TomlValue): Result<T, Array<CJMPError>> {
        if (let Some(v) <- tv && let Some(tstr) <- (v as TomlString)) {
            parse(ctx, tstr.value)
        } else {
            Err([TypeError(ctx.location, T.typename())])
        }
    }
    static func parse(_: ParseContext<T>, value: String): Result<T, Array<CJMPError>>
}

sealed interface ConfigTable<T> <: ConfigObject<T> where T <: ConfigTable<T> {
    static func isOptional(): Bool {
        false
    }
    static func typename(): String {
        "table"
    }
    static func parse(ctx: ParseContext<T>, tv: ?TomlValue): Result<T, Array<CJMPError>> {
        if (let Some(v) <- tv && let Some(tobj) <- (v as TomlObject)) {
            parse(ctx, tobj)
        } else {
            Err([TypeError(ctx.location, T.typename())])
        }
    }
    static func parse(ctx: ParseContext<T>, tobj: TomlObject): Result<T, Array<CJMPError>>
}

extend Bool <: ConfigObject<Bool> {
    public static func isOptional(): Bool {
        false
    }
    public static func typename(): String {
        "boolean"
    }
    public static func parse(ctx: ParseContext<Bool>, tv: ?TomlValue): Result<Bool, Array<CJMPError>> {
        if (let Some(v) <- tv && let Some(tbool) <- (v as TomlBoolean)) {
            Ok(tbool.value)
        } else {
            Err([TypeError(ctx.location, Bool.typename())])
        }
    }
}

extend String <: ConfigString<String> {
    public static func isOptional(): Bool {
        false
    }
    public static func parse(_: ParseContext<String>, value: String): Result<String, Array<CJMPError>> {
        Ok(value)
    }
}

extend Path <: ConfigString<Path> {
    public static func isOptional(): Bool {
        false
    }
    public static func typename(): String {
        "path"
    }
    public static func parse(ctx: ParseContext<Path>, value: String): Result<Path, Array<CJMPError>> {
        if (value.isEmpty()) {
            Err([ErrorWrapper(ctx.location, tr("value of type `path` cannot be empty",
                "`path` 类型的值不能为空"))])
        } else { Ok(Path(value)) }
    }
}

@Derive[Hashable, Equatable]
public struct QName <: ToString {
    @DeriveExclude private let _splitted: Array<String>
    private QName(
        public let value: String
    ) {
        _splitted = value.split(".")
    }

    public func toString(): String {
        value
    }

    public prop size: Int64 {
        get() {
            _splitted.size
        }
    }

    public prop root: String {
        get() {
            assertion { _splitted.size > 0 }
            _splitted[0]
        }
    }

    public func get(index: Int64): ?String {
        _splitted.get(index)
    }

    public static func fromString(s: String): Result<QName, String> {
        let value = s.trimAscii()
        // ASCII letters, digits, and underscores. First character can't be digit
        let single = "[a-zA-Z_][a-zA-Z0-9_]*"
        // - May be separated by dots
        // - Cannot start with a dot
        // - Cannot end with dot
        // - Cannot have consecutive dots
        // - Can have spaces before and after dot
        let regex = Regex("^${single}(?:[ ]*\\.[ ]*${single})*$")
        if (regex.matches(value)) {
            return Ok(QName(value.replace(" ", "")))
        } else {
            return Err(tr("value `${value}` should be dot-separated qname, where each part matches regex `${single}`",
                "值 `${value}` 应为以点分隔的限定名，且每一部分匹配正则表达式 `${single}`"))
        }
    }
}

extend QName <: ConfigString<QName> {
    public static func isOptional(): Bool {
        false
    }
    public static func typename(): String {
        "qname"
    }
    public static func parse(ctx: ParseContext<QName>, value: String): Result<QName, Array<CJMPError>> {
        QName.fromString(value).mapErr {err => [ErrorWrapper(ctx.location, err)]}
    }
}

extend<T> ?T <: ConfigObject<?T> where T <: ConfigObject<T> {
    public static func isOptional(): Bool {
        true
    }
    public static func typename(): String {
        "${T.typename()} | nothing"
    }
    public static func parse(ctx: ParseContext<?T>, tv: ?TomlValue): Result<?T, Array<CJMPError>> {
        match (tv) {
            case None => Ok(None)
            case _ => T.parse(ctx.underlying(), tv).map {it => Some(it)}
        }
    }
}

public class Sequence<T> <: ConfigObject<Sequence<T>> & Iterable<Node<T>> where T <: ConfigObject<T> {
    private Sequence(private let value: Array<Node<T>>) {}

    static func empty(): Sequence<T> {
        Sequence([])
    }
    public static func isOptional() {
        false
    }
    public static func typename(): String {
        "array[${T.typename()}]"
    }
    public static func parse(ctx: ParseContext<Sequence<T>>, tv: ?TomlValue): Result<Sequence<T>, Array<CJMPError>> {
        let tarray = if (let Some(v) <- tv && let Some(tarray) <- (v as TomlArray)) {
            tarray
        } else {
            return Err([TypeError(ctx.location, typename())])
        }

        tarray.value.iterator().enumerate().allResult { pair: (Int64, TomlValue) =>
            let (i, dm) = pair
            let ctx = ctx.getContext<T>(i.toString())
            T.parse(ctx, dm).map { it => Node(it, ctx.location) }
        }.map { it => Sequence(it) }
    }

    public func iterator(): Iterator<Node<T>> {
        value.iterator()
    }
}

public struct SourceSetSchema <: ConfigTable<SourceSetSchema> {
    private SourceSetSchema(
        public let name: Node<?String>,
        public let srcDir: Node<Path>,
        public let features: Node<Sequence<QName>>,
        public let product: Node<?Bool>
    ) { }

    public static func parse(ctx: ParseContext<SourceSetSchema>, tobj: TomlObject): Result<SourceSetSchema, Array<CJMPError>> {
        let name = ctx.parseField<?String>(tobj, "name")
        let srcDir = ctx.parseField<Path>(tobj, "src-dir")
        let features = ctx.parseField<Sequence<QName>>(tobj, "features")
        let product = ctx.parseField<?Bool>(tobj, "product")

        combineChecks(combineChecks(name, srcDir), combineChecks(features, product)).map { fields =>
            let ((id, path), (required, isProduct)) = fields
            SourceSetSchema(id, path, required, isProduct)
        }
    }
}

public enum FeatureSchema <: ConfigTable<FeatureSchema> {
    | Single(Node<QName>, Node<Sequence<QName>>)
    | Multiple(Node<Sequence<QName>>)

    public static func parse(ctx: ParseContext<FeatureSchema>, tobj: TomlObject): Result<FeatureSchema, Array<CJMPError>> {
        tryParseSingle(ctx, tobj).flatMapErr { errs1 =>
            tryParseMultiple(ctx, tobj).mapErr { errs2: Array<CJMPError> =>
                [MultipleAlternativesError(ctx.location, [errs1, errs2])]
            }
        }
    }

    private static func tryParseSingle(ctx: ParseContext<FeatureSchema>, tobj: TomlObject): Result<FeatureSchema, Array<CJMPError>> {
        let name = ctx.parseField<QName>(tobj, "name")
        let mapping = ctx.parseFieldOrDefault<Sequence<QName>>(tobj, "mapping") { Sequence<QName>.empty() }

        combineChecks(name, mapping).map { fields => Single(fields[0], fields[1]) }
    }

    private static func tryParseMultiple(ctx: ParseContext<FeatureSchema>, tobj: TomlObject): Result<FeatureSchema, Array<CJMPError>> {
        ctx.parseField<Sequence<QName>>(tobj, "names").map { names => Multiple(names) }
    }
}

public class PackageSchema <: ConfigTable<PackageSchema> {
    public static let empty: PackageSchema = PackageSchema(Node(Sequence<QName>.empty(), Location("unknown", [])))
    private PackageSchema(
        public let alwaysEnabledFeatures: Node<Sequence<QName>>
    ) { }

    public static func parse(ctx: ParseContext<PackageSchema>, tobj: TomlObject): Result<PackageSchema, Array<CJMPError>> {
        let alwaysEnabledFeatures = ctx.parseFieldOrDefault<Sequence<QName>>(tobj, "always-enabled-features") { Sequence<QName>.empty() }

        alwaysEnabledFeatures.map { it => PackageSchema(it) }
    }
}

public class CJMPConfigSchema <: ConfigTable<CJMPConfigSchema> {
    private CJMPConfigSchema(
        public let pkg: Node<PackageSchema>,
        public let feature: Node<Sequence<FeatureSchema>>,
        public let sourceSet: Node<Sequence<SourceSetSchema>>
    ) { }

    public static func parse(ctx: ParseContext<CJMPConfigSchema>, tobj: TomlObject): Result<CJMPConfigSchema, Array<CJMPError>> {
        let pkg = ctx.parseFieldOrDefault<PackageSchema>(tobj, "package") { PackageSchema.empty }
        let feature = ctx.parseFieldOrDefault<Sequence<FeatureSchema>>(tobj, "feature") { Sequence<FeatureSchema>.empty() }
        let sourceSet = ctx.parseFieldOrDefault<Sequence<SourceSetSchema>>(tobj, "source-set") { Sequence<SourceSetSchema>.empty() }

        combineChecks(pkg, feature, sourceSet).map { fields =>
            CJMPConfigSchema(fields[0], fields[1], fields[2])
        }
    }
}

public func parseCJMPConfigSchema(tv: TomlValue): Result<CJMPConfigSchema, Array<CJMPError>> {
    let ctx = ParseContext<CJMPConfigSchema>(Location("cjpm.toml", []))
    CJMPConfigSchema.parse(ctx, tv)
}

// Independent fields must report every failure in declaration order, including
// Err([]). A flatMap chain would stop at the first invalid field.
func combineChecks<A, B>(a: Result<A, Array<CJMPError>>, b: Result<B, Array<CJMPError>>): Result<(A, B), Array<CJMPError>> {
    match ((a, b)) {
        case (Ok(x), Ok(y)) => Ok((x, y))
        case (Err(left), Err(right)) => Err(left.concat(right))
        case (Err(errors), _) => Err(errors)
        case (_, Err(errors)) => Err(errors)
    }
}

func combineChecks<A, B, C>(a: Result<A, Array<CJMPError>>, b: Result<B, Array<CJMPError>>,
    c: Result<C, Array<CJMPError>>): Result<(A, B, C), Array<CJMPError>> {
    combineChecks(combineChecks(a, b), c).map { fields =>
        let ((x, y), z) = fields
        (x, y, z)
    }
}

extend <T, E> Array<Result<T, Array<E>>> {
    public func join(): Result<Array<T>, Array<E>> {
        this.allResult { it => it }
    }
}

extend <T, E> Result<T, E> {
    func assert(condition: (T) -> Bool, err: (T) -> E): Result<T, E> {
        match (this) {
            case Ok(t) => if (!condition(t)) { Err(err(t)) } else { Ok(t) }
            case Err(e) => Err(e)
        }
    }

    func arrErr(): Result<T, Array<E>> {
        mapErr { e => [ e ]}
    }
}

extend <T> Option<T> {
    func apply<U, E>(transform: (T) -> Result<U, E>): Result<Option<U>, E> {
        match (this) {
            case Some(v) => transform(v).map { it => Some(it) }
            case None => Ok(None)
        }
    }
}

extend <T> Node<T> <: Hashable where T <: Hashable {
    public func hashCode(): Int64 {
        this.value.hashCode()
    }
}
