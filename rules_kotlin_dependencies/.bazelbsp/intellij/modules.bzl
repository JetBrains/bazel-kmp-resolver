load("//.bazelbsp/modules:cc_info.bzl", cc_info = "module")
load("//.bazelbsp/modules:cc_toolchain_info.bzl", cc_toolchain_info = "module")
load("//.bazelbsp/modules:extra_rules_info.bzl", extra_rules_info = "module")
load("//.bazelbsp/modules:foreign_cc_info.bzl", foreign_cc = "module")
load("//.bazelbsp/modules:go_info.bzl", go_info = "module")
load("//.bazelbsp/modules:java_common_info.bzl", java_common_info = "module")
load("//.bazelbsp/modules:java_info.bzl", java_info = "module")
load("//.bazelbsp/modules:java_toolchain_info.bzl", java_toolchain_info = "module")
load("//.bazelbsp/modules:jvm_info.bzl", jvm_info = "module")
load("//.bazelbsp/modules:kotlin_info.bzl", kotlin_info = "module")
load("//.bazelbsp/modules:proto_info.bzl", proto_info = "module")
load("//.bazelbsp/modules:protobuf_info.bzl", protobuf_info = "module")
load("//.bazelbsp/modules:py_info.bzl", py_info = "module")
load("//.bazelbsp/modules:python_info.bzl", python_info = "module")
load("//.bazelbsp/modules:run_info.bzl", run_info = "module")
load("//.bazelbsp/modules:scala_info.bzl", scala_info = "module")
load("//.bazelbsp/modules:test_info.bzl", test_info = "module")
# Copyright 2026 JetBrains s.r.o.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#    http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.


# modules bundled in the IntelliJ aspect
MODULES = [
    run_info,
    test_info,
    extra_rules_info,
    cc_info,
    foreign_cc,
    cc_toolchain_info,
    java_info,
    java_toolchain_info,
    java_common_info,
    jvm_info,
    kotlin_info,
    scala_info,
    go_info,
    py_info,
    python_info,
    protobuf_info,
    proto_info,
]