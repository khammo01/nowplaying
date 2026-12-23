// One osascript/WindowServer client for the lifetime of the collector.
// Requests are JSON lines, escaped ASCII on input; replies are JSON lines.
ObjC.import('Foundation');
function run() {
    const input = $.NSFileHandle.fileHandleWithStandardInput;
    const output = $.NSFileHandle.fileHandleWithStandardOutput;
    const scripts = new Map();
    let buffer = '';
    const send = response => {
        const line = $.NSString.stringWithString(JSON.stringify(response) + '\n');
        output.writeData(line.dataUsingEncoding($.NSUTF8StringEncoding));
    };
    for (;;) {
        const data = input.availableData;
        if (Number(data.length) === 0) return;
        const chunk = ObjC.unwrap($.NSString.alloc.initWithDataEncoding(data, $.NSUTF8StringEncoding));
        if (!chunk) return;
        buffer += chunk;
        let end;
        while ((end = buffer.indexOf('\n')) !== -1) {
            const line = buffer.slice(0, end);
            buffer = buffer.slice(end + 1);
            if (!line) continue;
            try {
                const req = JSON.parse(line);
                let script = scripts.get(req.source);
                if (!script) {
                    script = $.NSAppleScript.alloc.initWithSource(req.source);
                    const error = Ref();
                    if (!script.compileAndReturnError(error)) {
                        send({ok:false, number:0});
                        continue;
                    }
                    if (scripts.size >= 16) scripts.clear();
                    scripts.set(req.source, script);
                }
                const error = Ref();
                const result = script.executeAndReturnError(error);
                if (!result || result.isNil()) {
                    send({ok:false, number:0});
                } else {
                    // The polling scripts return text, including JSON, or a scalar.
                    const resultText = ObjC.unwrap(result.stringValue);
                    send({ok:true, result:resultText == null ? '' : String(resultText)});
                }
            } catch (_) {
                send({ok:false, number:0});
            }
        }
    }
}
