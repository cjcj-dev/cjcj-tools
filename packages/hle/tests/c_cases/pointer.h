// Copyright (c) Huawei Technologies Co., Ltd. 2026. All rights reserved.
// This source file is part of the Cangjie project, licensed under Apache-2.0
// with Runtime Library Exception.
//
// See https://cangjie-lang.cn/pages/LICENSE for license information.

const int num = 42;
int* ptr = &num;

// Pointer to a callback taking two integers.
typedef int (*callback_func)(int, int);
void* testPointer(int a);
