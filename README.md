# Hitty Clásico

Cliente y servidor nativos de Godot para las salas clásicas de Hitty. Al iniciar sesión o crear una cuenta se abre el navegador de salas. El hotel incluye chat, catálogo, inventario, amigos, Wired, juegos de sala y la ruta de recompensas de introducción.

## Avance de la conversión de web a Godot

**Avance general estimado del hotel clásico: 70–75 %.** El cliente y el servidor de juego se ejecutan en Godot. MySQL guarda las cuentas, salas y demás datos.

| Área | Avance estimado | Qué cubre |
| --- | ---: | --- |
| Servidor y funciones principales | 75–85 % | Acceso, salas, chat, catálogo, inventario y amigos. |
| Diseño e interfaz | 55–65 % | El HUD, el navegador y los ajustes ya están en Godot. Quedan ventanas y detalles visuales por igualar. |
| Movimiento y cámara | 80–90 % | El avatar camina en las ocho direcciones. Falta pulir casos y escenas específicas. |
| Animaciones y efectos | 60–70 % | Hay animaciones de avatar y efectos. Quedan variantes y transiciones por convertir. |
| Tipografía | 60–70 % | Quedan tamaños, espaciados y alineaciones por ajustar. |
| Wired y funciones avanzadas | 40–55 % | Hay una base jugable y aún faltan opciones y comportamientos de la web. |

El 100 % representa la equivalencia funcional y visual con el clásico web. Los porcentajes son estimaciones y el MMO queda fuera de esta conversión.

## Abrir en Windows

Usa Godot 4.7 o posterior de 64 bits, una base MySQL 8 con el esquema de Hitty y una copia local del paquete de recursos. Arranca MySQL antes de iniciar Godot. La ruta de recompensas comparte las tablas de la versión web de Hitty `hitty_volt_progress`, `hitty_volt_track_rights` y `hitty_volt_premium_baseline`.

1. Copia `server.example.json` a `server.local.json` y rellena la configuración de MySQL. `native_room_scope` identifica el conjunto de salas creadas desde el servidor.
2. Ejecuta el lanzador en PowerShell con las rutas de tu equipo.

```powershell
.\Abrir-Clasico.ps1 -Godot 'C:\Godot\Godot.exe' -Config .\server.local.json -Content 'C:\Hitty\Pack Habboworld'
```

El paquete local proporciona figuras, muebles y recursos de sonido y minijuegos. Si solo tienes la carpeta Nitro, indica su ruta con `HITTY_CLASSIC_ASSETS`. El servidor escucha en la interfaz local. El punto de entrada del cliente es `godot-client/project.godot`. El del servidor es `godot-server/project.godot`. Los proyectos incluyen presets de exportación para Windows.

## Extensión del servidor

`godot-server/bin/hitty_auth.dll` proporciona bcrypt, JSON y análisis de HTML en Windows x64. Su código está en `godot-server/native_auth`. Para recompilarla, coloca [godot-cpp](https://github.com/godotengine/godot-cpp) en `vendor/godot-cpp` con el commit `2bb1acf6f8ae1ce96ac7b9ba3a10b499c59c49ec` y [Lexbor](https://github.com/lexbor/lexbor) en `vendor/lexbor-2.4` con el commit `e01ece21c216a1ef0147cefcd77782d2d25d7d4a`. Aplica `lexbor.patch` desde la raíz de Lexbor antes de compilar.

```powershell
cmake -S godot-server/native_auth -B build/native-auth -G 'Visual Studio 17 2022' -A x64
cmake --build build/native-auth --config Release --target hitty_auth
```

Los avisos de dependencias están en `licenses/`.
