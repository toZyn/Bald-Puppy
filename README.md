# Pi Agent para LuaJIT

Adaptación de [Pi 1.12.0, revisión 58ac65d](https://github.com/earendil-works/pi/tree/58ac65df2476a35430267a9d0c77fb9f9cb9a5a4). Licencia MIT. La compatibilidad es parcial. Esta rama todavía no está validada para producción.

## Instalación

Probado en Debian 13 x86-64 con glibc, LuaJIT 2.1 y lua-cjson. Usa curl, Bash, coreutils y ripgrep. Readline 8 permite editar la entrada e invocar el historial de la terminal. El código de ejecución y las pruebas están escritos en Lua.

```sh
sudo apt install luajit lua-cjson curl bash coreutils ripgrep libreadline8t64 make
make test
make install
export PATH="$HOME/.local/bin:$PATH"
pi-lua --help
```

También puedes invocar `luajit pi.lua` desde la raíz del repositorio. La instalación usa `~/.local/bin/pi-lua` y `~/.local/lib/pi-lua`. Admite `make install PREFIX=/ruta`.

## Uso

El modelo debe estar disponible en el servidor elegido. El siguiente ejemplo presupone que Ollama ya sirve un modelo llamado qwen2.5-coder.

```sh
export PI_MODEL=qwen2.5-coder
pi-lua --no-tools --no-session -p "Explica qué es una corrutina"
pi-lua --tools read,grep,find,ls -p "Resume el README"
pi-lua --tools read,grep,find,ls
```

**Permisos.** Por defecto, el modelo puede usar read, bash, edit y write sin confirmación. Se ejecutan con los permisos, las variables de entorno y el acceso a archivos de tu usuario. Bash puede ejecutar cualquier comando. El directorio de trabajo no es un aislamiento. Usa un entorno desechable sin datos sensibles cuando pruebes código o modelos de terceros. Incluso con solo lectura, el proveedor recibe los resultados de las herramientas. Las extensiones Lua se ejecutan con acceso completo al proceso.

`--max-turns N` limita las solicitudes por instrucción. `--system-prompt` configura las instrucciones de una sesión nueva. `--mode json` emite eventos JSONL. Para texto desde stdin usa `-p` sin mensaje.

### Proveedores

| --provider | API | Variable para la URL predeterminada | Verificación |
| --- | --- | --- | --- |
| ollama | /api/chat en localhost:11434 | Ninguna | Eventos simulados |
| openai | Chat Completions | OPENAI_API_KEY | Inferencia local con llama.cpp |
| openai-responses | Responses | OPENAI_API_KEY | Eventos simulados |
| anthropic | Messages | ANTHROPIC_API_KEY | Eventos simulados |

`PI_PROVIDER` y `PI_MODEL` fijan valores por defecto. Para un servidor compatible pasa `--base-url` con la raíz de la API. Si usas una URL personalizada con los adaptadores de OpenAI o Anthropic, solo se envía la clave de `PI_API_KEY`. La conexión exige HTTPS salvo localhost y 127.0.0.1 con puerto.

```sh
pi-lua --provider openai --base-url http://127.0.0.1:8080/v1 --model local --tools read
```

### Historial

Las sesiones usan JSONL v3 en `~/.pi-lua/agent/sessions` o bajo `PI_CODING_AGENT_DIR`. Se guardan en texto claro, incluidas las respuestas de las herramientas. Cada archivo admite un escritor. La ruta predeterminada es independiente del historial de Pi. Usa copias para probar sesiones del original, ya que la compatibilidad de los tipos de entrada es limitada.

- `-c` recupera la sesión más reciente del directorio. `--session FILE` abre o crea un archivo. `--no-session` mantiene todo en memoria.
- `/tree` lista entradas y padres. `/tree ID` cambia de rama. El siguiente mensaje se enlaza a esa entrada.
- `/compact` solicita al modelo un resumen de los turnos anteriores y conserva el turno más reciente. El archivo original conserva las entradas previas.
- `/new`, `/session`, `/model NAME`, `/help` y `/quit` controlan la sesión interactiva.

### RPC y extensiones

`--mode rpc` lee comandos JSONL y devuelve respuestas y eventos por stdout. El cliente puede enviar `abort`, `steer` y `follow_up` durante una consulta. También admite `prompt`, `get_state`, `get_messages`, `get_last_assistant_text`, `get_entries`, `get_tree`, `compact`, `clear_queue`, `new_session`, `set_model` dentro del proveedor activo, `set_steering_mode` y `set_follow_up_mode`.

```sh
printf '%s\n' '{"id":"a","type":"get_state"}' | pi-lua --model local --no-session --mode rpc
```

Una extensión cargada con `-e archivo.lua` devuelve una función que recibe el agente. Por ejemplo, para bloquear Bash en la aplicación sin alterar otras herramientas, guarda esta función en un archivo de confianza.

```lua
return function(app)
  app.options.beforeToolCall = function(info)
    if info.toolCall.name == "bash" then
      return {block=true, reason="Bash desactivado"}
    end
  end
end
```

### Biblioteca

`require("agent")` expone new, agentLoop, agentLoopContinue, runAgentLoop, runAgentLoopContinue, runToolCall y setDefaultStreamFn. El proveedor llama a update para los eventos parciales y devuelve el mensaje final. Consume el iterador hasta el final o llama a result para completar el turno.

```lua
local agent = require("agent")
local events = agent.agentLoop({{role="user",content="hola"}}, {messages={}}, {
  model="local",
  streamFn=require("provider").new("openai","http://127.0.0.1:8080/v1")
})
for e in events do print(e.type) end
local messages=events:result()
```

## Cobertura y límites

`make test` ejecuta seis archivos de pruebas sin servicios externos, con JIT activado y desactivado. Las cinco trazas de test/events.txt se obtuvieron del bucle TypeScript con respuestas simuladas. Comparan orden de eventos, roles y errores. El resto comprueba adaptadores con datos sintéticos, herramientas en archivos temporales, concurrencia, cancelación, sesiones, resúmenes, colas y RPC. `make bench` mide CPU de 100 000 turnos sin inferencia ni red.

La terminal usa Readline y carece de la interfaz visual completa de Pi. Faltan proveedores, OAuth, proxy, compatibilidad con extensiones TypeScript, catálogo y precios de modelos, manejo completo de imágenes y razonamiento, reintentos y compactación automática. RPC y las sesiones cubren un subconjunto del protocolo. La validación de esquemas cubre los campos de las herramientas incluidas. Las ediciones requieren coincidencias literales. Los procesos externos se solapan mediante corrutinas. Las operaciones de archivo síncronas aún pueden bloquear la ejecución. La implementación usa interfaces de Linux y glibc.
