#!/usr/bin/env python3
"""Minimal reader of packages/protocol/proto/simcompanion/v1/envelope.proto.

Scope: the proto3 subset this repository uses (top-level messages and enums, scalar /
enum / message fields, `repeated`, `optional`, one `oneof` in Envelope). It is a fixture
tool for the reference codec and for generating test-support SF1 mappers
(gen_catalogue_semantics.py); it is not a general .proto parser. It fails loudly on
anything it does not understand.
"""
from __future__ import annotations

import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
PROTO = ROOT / "packages/protocol/proto/simcompanion/v1/envelope.proto"

SCALARS = {"uint32": "u32", "uint64": "u64", "bool": "bool", "bytes": "bytes", "string": "string"}


class Field:
    def __init__(self, name: str, number: int, type_name: str, label: str):
        self.name, self.number, self.type_name, self.label = name, number, type_name, label

    @property
    def repeated(self) -> bool:
        return self.label == "repeated"

    @property
    def optional(self) -> bool:
        return self.label == "optional"

    def __repr__(self):
        return f"Field({self.label} {self.type_name} {self.name} = {self.number})"


class Schema:
    def __init__(self, messages: dict[str, list[Field]], enums: dict[str, dict[str, int]],
                 body: list[Field]):
        self.messages, self.enums, self.body = messages, enums, body

    def kind(self, f: Field) -> str:
        """u32/u64/bool/bytes/string, 'enum', or the message name."""
        if f.type_name in SCALARS:
            return SCALARS[f.type_name]
        if f.type_name in self.enums:
            return "enum"
        if f.type_name in self.messages:
            return f.type_name
        raise ValueError(f"unknown type {f.type_name}")

    def reachable(self, roots: list[str]) -> list[str]:
        """Message names reachable from roots, roots first, in first-seen order."""
        out: list[str] = []
        todo = list(roots)
        while todo:
            m = todo.pop(0)
            if m in out:
                continue
            out.append(m)
            todo += [f.type_name for f in self.messages[m] if f.type_name in self.messages]
        return out


def _strip_comments(text: str) -> str:
    text = re.sub(r"/\*.*?\*/", "", text, flags=re.S)
    return re.sub(r"//[^\n]*", "", text)


FIELD_RE = re.compile(r"^(repeated |optional )?([A-Za-z_][A-Za-z0-9_]*) ([a-z_][a-z0-9_]*) = (\d+);$")
ENUM_VALUE_RE = re.compile(r"^([A-Z][A-Z0-9_]*) = (\d+);$")


def load(path: Path = PROTO) -> Schema:
    text = _strip_comments(path.read_text())
    messages: dict[str, list[Field]] = {}
    enums: dict[str, dict[str, int]] = {}
    body: list[Field] = []
    tokens = re.findall(r"[{}]|[^{}]+", text)
    stack: list[tuple[str, str]] = []   # (kind, name)
    for tok in tokens:
        if tok == "{":
            continue
        if tok == "}":
            stack.pop()
            continue
        stmts = [s.strip() for s in tok.replace(";", ";\n").split("\n") if s.strip()]
        for s in stmts:
            m = re.match(r"^(message|enum|oneof) ([A-Za-z_][A-Za-z0-9_]*)$", s)
            if m:
                kind, name = m.groups()
                stack.append((kind, name))
                if kind == "message":
                    if len(stack) != 1:
                        raise ValueError("nested messages are not supported")
                    messages[name] = []
                elif kind == "enum":
                    enums[name] = {}
                continue
            if not stack:
                if re.match(r"^(syntax|package|option|import) ", s):
                    continue
                raise ValueError(f"unexpected top-level statement: {s}")
            kind, name = stack[-1]
            if kind == "enum":
                ev = ENUM_VALUE_RE.match(s)
                if not ev:
                    raise ValueError(f"bad enum value in {name}: {s}")
                enums[name][ev.group(1)] = int(ev.group(2))
                continue
            if s.startswith("reserved "):
                continue
            fm = FIELD_RE.match(s)
            if not fm:
                raise ValueError(f"bad field in {name}: {s}")
            label = (fm.group(1) or "").strip()
            f = Field(fm.group(3), int(fm.group(4)), fm.group(2), label)
            if kind == "oneof":
                msg = stack[-2][1]
                messages[msg].append(f)
                if msg == "Envelope" and name == "body":
                    body.append(f)
            else:
                messages[name].append(f)
    if stack:
        raise ValueError("unbalanced braces")
    return Schema(messages, enums, body)


if __name__ == "__main__":
    s = load()
    print(f"{len(s.messages)} messages, {len(s.enums)} enums, {len(s.body)} bodies")
