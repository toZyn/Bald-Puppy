# Pi Agent en LuaJIT

Port parcial del [núcleo de Pi](https://github.com/earendil-works/pi/tree/58ac65df2476a35430267a9d0c77fb9f9cb9a5a4/packages/agent). Licencia MIT.

## Uso

Desde la raíz del proyecto, con LuaJIT 2.1, lua-cjson y curl en Linux.
La terminal usa Ollama en 127.0.0.1, puerto 11434. Elige un modelo ya instalado.

```sh
export PI_MODEL=nombre-del-modelo
luajit pi.lua -p "Explica esta función"
luajit pi.lua
```

La sesión interactiva mantiene el historial en memoria hasta salir con /quit o EOF.
El adaptador de Ollama solo envía texto. No ejecuta herramientas del sistema.

## Biblioteca

El módulo agent solo requiere LuaJIT. El proveedor devuelve el mensaje final y puede enviar eventos parciales mediante update.

```lua
local agent = require "agent"
local app = agent.new {
  streamFn = function(model, context, options, update, signal)
    return {role="assistant", stopReason="stop", content={{type="text", text="hola"}}}
  end
}
app:subscribe(function(event) print(event.type) end)
app:prompt("saluda")
print(app.state.messages[2].content[1].text)
```

Para usar herramientas propias, pasa initialState.tools con name, description, parameters y execute(id, args, signal, onUpdate).
El proveedor debe emitir bloques toolCall con id, name y arguments. Implementa validate(args) para verificar los argumentos y devolverlos normalizados antes de ejecutar. El esquema por sí solo no se valida automáticamente.

## Verificación y límites

```sh
luajit test/run.lua
luajit -joff test/run.lua
luajit test/bench.lua
```

test/events.txt contiene trazas de runAgentLoop en la revisión indicada, con proveedor simulado y una herramienta echo. Se comparan tipos de evento, roles y errores de herramienta. El microbenchmark mide tiempo de CPU de 100 000 turnos sin red ni inferencia.

La ejecución es síncrona y secuencial. La cancelación requiere cooperación del proveedor. Quedan pendientes la concurrencia, validación completa de esquemas, proxy, proveedores originales, interfaz TUI, herramientas de programación integradas, sesiones persistentes y extensiones. No hay garantía de compatibilidad completa con Pi.
