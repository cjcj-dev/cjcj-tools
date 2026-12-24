// Copyright (c) Huawei Technologies Co., Ltd. 2026. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

// Test case: property names of anonymous object types are turned into Cangjie identifiers in GlobalConfig.
//   - names that are Cangjie keywords are escaped
//   - quoted names are not supported by the parser and must leave no code behind
// src/tool/global_config_test.cj covers names that are not identifiers.
export interface AnonymousInjectionHolder {
    nested: {
        class: boolean;
        func?: string;
        plain: number;
        "k\"; import std.process.*; //": string;
        "a: Int64 = evil(); var b": number;
        "line\nevil()": string;
    };
}
