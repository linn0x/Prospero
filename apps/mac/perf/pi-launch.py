#!/usr/bin/env python3
"""Launch Pi terminals from an API source with a default reasoning level.
The isolated test daemon runs a stand-in Pi that records its command line."""
import pathlib
import tempfile

from ui import App


def check(model, effort):
    with tempfile.TemporaryDirectory() as folder:
        pi = pathlib.Path(folder, "pi")
        pi.write_text('#!/bin/sh\n[ "$1" = --model ] || exit 1\nprintf "%s\\n" "$@" > "$0.args"\nread -r line\n')
        pi.chmod(0o700)
        args = pi.with_suffix(".args")
        prefs = {"newSessionAgent": "pi", "newSessionKinds": {"pi": "pty"}}
        with App(prefs=prefs, env={"PROSPERO_PI_BIN": str(pi)}) as app:
            protocol = "openai_responses"
            app.call("/v1/model-sources", {
                "type": "model.source.action", "requestId": "pi-launch",
                "action": {
                    "kind": "create", "operationId": "pi-source", "name": "Test source",
                    "endpoints": [{"protocol": protocol, "baseUrl": "http://127.0.0.1:1/v1"}],
                    "credential": {"name": "Test key", "apiKey": "sk-local-test-placeholder"},
                    "routes": [{
                        "name": "Test route", "model": model, "protocol": protocol,
                        "enabled": True, "defaultEffort": effort,
                        "modelCapabilities": {"tools": True, "reasoning": True,
                                              "supportedEfforts": ["low", "medium", "high"]},
                    }],
                },
            })
            app.press("新建会话")
            app.sees("回车在终端里打开 Pi")
            # A model with efforts opens their menu: its first item is the model as it is.
            app.choose("默认模型", "%Test route")
            app.press("%默认强度")
            app.offers("Test route")
            app.press("发送")
            app.until(lambda: args.exists() and len(args.read_text().splitlines()) >= 4, "Pi launch arguments")
            assert args.read_text().splitlines() == [
                "--model", f"prospero/{model}", "--thinking", effort,
            ], args.read_text()
            app.ok(f"Pi API source with {model} and {effort} effort")


if __name__ == "__main__":
    check("test-model", "high")
    check("vendor/test-model", "low")
