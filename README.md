# Bald Puppy

Adaptación de [Pi 1.12.0, revisión 58ac65d](https://github.com/earendil-works/pi/tree/58ac65df2476a35430267a9d0c77fb9f9cb9a5a4). Licencia MIT. La compatibilidad es parcial. Esta rama todavía no está validada para producción.

## Instalación

Probado en Debian 13 y Alpine Linux 3.21 en x86-64, con LuaJIT 2.1 y lua-cjson. LuaJIT accede a libcurl, libunistring y la terminal mediante FFI. Las extensiones se ejecutan en LuaJIT y no requieren Node.js. El código del agente está escrito en Lua.

```sh
sudo apt install luajit lua-cjson libcurl4t64 libunistring5 bash coreutils ripgrep util-linux findutils make
make install
export PATH="$HOME/.local/bin:$PATH"
bald-puppy
```

En Alpine Linux instala las dependencias con `apk add luajit lua5.1-cjson libcurl libunistring bash coreutils ripgrep util-linux findutils make` y ejecuta `make install`. `make check` comprueba LuaJIT, cjson, libcurl y Bash antes de instalar. `make uninstall` elimina la instalación del prefijo elegido. Se pueden definir `PREFIX`, `BINDIR`, `LIBDIR`, `LUAJIT` y `SHELL_PATH` para adaptarlos al entorno.

Si LuaJIT no encuentra `cjson.safe`, instala LuaRocks, las cabeceras de Lua 5.1 y un compilador de C. Luego ejecuta `make deps PREFIX=/ruta` y `make install PREFIX=/ruta`. Esto instala lua-cjson en el directorio del agente y el lanzador incluye esa ruta al cargar módulos. Usa el mismo prefijo en ambos comandos.

En Android y otros sistemas que usan Bionic, la compatibilidad todavía no está validada. Algunas funciones usan interfaces específicas de Linux y requieren pruebas en el dispositivo.

También puedes invocar `luajit src/pi.lua` desde la raíz del repositorio. La instalación usa `~/.local/bin/pi-lua` y `~/.local/lib/pi-lua`. Admite `make install PREFIX=/ruta`.

## Uso

Ejecuta `bald-puppy` o `pi-lua` para abrir la interfaz. Puedes empezar sin conexión. Usa `/login` para consultar los proveedores, `/login nombre` para guardar una clave en texto claro con permisos 0600 en `~/.pi-lua-auth`, `/logout nombre` para eliminarla, `/model` para buscar entre modelos disponibles y `/model ollama/qwen` para elegir un modelo local por nombre. El catálogo incluye modelos que requieren credenciales. Pulsa Esc para cerrar el selector. Usa `/session`, `/hotkeys` y `/help` para explorar los controles.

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
| llama.cpp | /v1/chat/completions | LLAMA_API_KEY | Inferencia y lectura de archivo con Qwen2.5 |
| google | Gemini | GEMINI_API_KEY | Eventos simulados |
| anthropic | Messages | ANTHROPIC_API_KEY | Eventos simulados |

`PI_PROVIDER` y `PI_MODEL` fijan valores por defecto. Para un servidor compatible pasa `--base-url` con la raíz de la API. Si usas una URL personalizada con los adaptadores de OpenAI o Anthropic, solo se envía la clave de `PI_API_KEY`. La conexión exige HTTPS salvo localhost y 127.0.0.1 con puerto.

```sh
pi-lua --provider openai --base-url http://127.0.0.1:8080/v1 --model local --tools read
```

Con llama.cpp puedes omitir el modelo si el servidor lo anuncia. En modo interactivo consulta el servidor local al enviar la primera instrucción si has elegido ese proveedor y no has indicado un modelo.

```sh
pi-lua --provider llama.cpp --base-url http://127.0.0.1:18081 --tools read --no-session -p 'Lee dato.txt'
pi-lua --list-models
```

El catálogo incluido contiene metadatos de modelos y precios. La presencia de un modelo no garantiza acceso ni compatibilidad con todas las opciones. Los precios pueden cambiar. Usa `--no-retry` y `--no-auto-compact` para desactivar los reintentos de transporte y la compactación automática.

`--login kimi-coding` inicia la autorización por código de dispositivo. Los datos de acceso quedan en texto claro con permisos 0600 en `~/.pi-lua-auth`. Usa `--logout kimi-coding` para eliminar el registro local. Las pruebas de autorización usan respuestas simuladas.

### Proveedores configurables

Guarda `models.json` en el directorio de usuario del agente. Este ejemplo agrega un servidor compatible con Chat Completions. Sustituye el identificador y los límites por los que anuncia tu servidor.

```json
{
  "providers": {
    "local": {
      "baseUrl": "http://127.0.0.1:8080/v1",
      "api": "openai-completions",
      "models": [{"id": "local-model", "contextWindow": 32768, "maxTokens": 4096}]
    }
  }
}
```

Selecciona `/model local/local-model`. También se admiten `openai-responses`, `anthropic-messages` y `google-generative-ai`. Puedes indicar `apiKey` y `headers` mediante valores literales o variables como `$MODEL_API_KEY`. La configuración no ejecuta comandos para obtener claves. Al cambiar la URL de un proveedor incorporado, configura explícitamente su autenticación.

| Proveedor | Variables de entorno |
| --- | --- |
| Azure OpenAI | `AZURE_OPENAI_API_KEY` y `AZURE_OPENAI_RESOURCE_NAME` o `AZURE_OPENAI_BASE_URL`. Para cambiar el nombre de despliegue usa `AZURE_OPENAI_DEPLOYMENT_NAME_MAP=modelo=despliegue` |
| Cloudflare Workers AI | `CLOUDFLARE_API_KEY` y `CLOUDFLARE_ACCOUNT_ID` |
| Cloudflare AI Gateway | Las anteriores y `CLOUDFLARE_GATEWAY_ID` |
| Vertex AI en modo Express | `GOOGLE_CLOUD_API_KEY` |

Estos cuatro adaptadores tienen pruebas locales de construcción de solicitudes. La autenticación y la inferencia reales requieren validación con cada servicio.

### Historial

Las sesiones usan JSONL v3 en `~/.pi-lua/agent/sessions` o bajo `PI_CODING_AGENT_DIR`. Se guardan en texto claro, incluidas las respuestas de las herramientas. Cada archivo admite un escritor. La ruta predeterminada es independiente del historial de Pi. Usa copias para probar sesiones del original, ya que la compatibilidad de los tipos de entrada es limitada.

- `-c` recupera la sesión más reciente del directorio. `--session FILE` abre o crea un archivo. `--no-session` mantiene todo en memoria.
- `/tree` lista entradas y padres. `/tree ID` cambia de rama. El siguiente mensaje se enlaza a esa entrada.
- `/compact` solicita al modelo un resumen de los turnos anteriores y conserva el turno más reciente. El archivo original conserva las entradas previas.
- `/new`, `/session`, `/model NAME`, `/help` y `/quit` controlan la sesión interactiva.

### Sesiones largas y comandos

La compactación automática usa los límites declarados por el modelo y el consumo comunicado por el proveedor. Puede resumir entre tandas de herramientas. El archivo JSONL conserva los resultados anteriores. Un resumen puede omitir detalles. Reabrir una sesión recupera el historial, sin reiniciar procesos interrumpidos. El transporte aplica un límite de baja velocidad de 600 segundos a las peticiones sin plazo explícito.

- `/resume`, `/tree`, `/fork`, `/thinking` y `/settings` ofrecen selección interactiva. `/scoped-models openai/*,anthropic/*` limita el ciclo de Ctrl+N. Ctrl+P abre la paleta de comandos. `/scoped-models all` restaura el conjunto completo.
- `/export copia.jsonl` guarda las entradas y ramas. `/import copia.jsonl` admite sesiones v3 del mismo directorio. El destino debe estar libre. La exportación HTML muestra la conversación activa.
- `/reload` vuelve a cargar los recursos y las extensiones. `/trust yes` y `/trust no` guardan la decisión para el directorio actual.
- `/copy` usa un programa de portapapeles del sistema. `/bug` genera un enlace al formulario del repositorio. `/changelog` muestra cambios de Bald Puppy.
- `/share gist` publica el HTML mediante GitHub CLI, incluido el contenido de las herramientas. Cualquier persona con la URL puede leerlo. No lo uses con sesiones confidenciales.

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

## Recursos y herramientas

La configuración de usuario reside en `~/.pi-lua/agent`. Usa `--trust-project` únicamente en proyectos de confianza. Permite leer configuración, instrucciones, plantillas y habilidades locales. Los servidores MCP configurados pueden ejecutar procesos con tus permisos. Desactivar las herramientas del modelo no aísla extensiones ni servidores.

Al iniciar se cargan `extensions/*.lua` y `extensions/*/init.lua` del directorio de usuario y, con `--trust-project`, de `.pi`. Estos archivos ejecutan código con todos los permisos del usuario. Usa `--no-extensions` para omitir el descubrimiento y cargar solo las extensiones indicadas con `-e`.

Los ejemplos instalados residen en `$PREFIX/lib/pi-lua/examples/extensions`. Desde el repositorio puedes probar `luajit src/pi.lua -e examples/extensions/hello.lua --tools hello`. Las extensiones pueden registrar comandos, herramientas y manejadores de eventos. `tool_search` permite descubrir y activar herramientas diferidas. `codemode` ejecuta Lua en un proceso con recursos limitados y permite invocar herramientas. No es una barrera de seguridad. Actívalos explícitamente con `--tools read,tool_search,codemode` si confías en las herramientas disponibles.

### Extensiones Lua

El inicializador recibe el agente. Los ejemplos en [examples/extensions](examples/extensions) muestran cómo registrar comandos y herramientas, guardar estado por rama y transformar la presentación. Los manejadores de eventos reciben el evento y el contexto. `pi:on` devuelve una función de desuscripción. Usa `pi.events.on` y `pi.events.emit` para intercambiar datos entre extensiones.

Los adaptadores Lua usan funciones en lugar de promesas. `registerPendingNamespace` acepta un cargador que se ejecuta al consultar herramientas. Los renderizadores devuelven texto para la terminal. `registerProvider` admite un protocolo conocido o una función Lua `streamSimple(model, context, options, update, signal)` que emite actualizaciones y devuelve el mensaje final. `registerVirtualModel` permite seleccionar un modelo físico por petición. El enrutamiento y los componentes gráficos tienen diferencias con las interfaces de Pi.

## Cobertura y límites

La interfaz de terminal, la presentación de imágenes, los proveedores, la autenticación, los formatos de sesión, RPC, MCP y la API de extensiones tienen diferencias frente a Pi. Las extensiones JavaScript y TypeScript requieren traducción. Se incluyen 14 ejemplos portados a Lua. El validador de esquemas cubre un subconjunto de JSON Schema. Las operaciones síncronas de archivo pueden bloquear el proceso. Las pruebas locales no certifican los servicios en la nube.

## Paquete Debian

En Debian 13 amd64, `make deb` genera `pi-lua_amd64.deb` con dpkg-deb. Instálalo mediante `sudo apt install ./pi-lua_amd64.deb`. El paquete declara las dependencias del sistema e instala el lanzador en `/usr/bin/pi-lua`. Para cambiar el destino del archivo usa `make deb DEB_OUTPUT=/ruta/pi-lua.deb`.
