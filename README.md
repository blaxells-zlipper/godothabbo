# Hitty Clásico

Versión de escritorio del hotel clásico. Al iniciar sesión o crear una cuenta, entras directamente al navegador de salas. Puedes visitar y crear salas, chatear, usar el catálogo y el inventario, añadir amigos y jugar a SnowStorm, BattleBall y Lido Diving.

El cliente y el servidor de juego corren en Godot con GDScript. MySQL guarda las cuentas y las salas. Para jugar en el mismo equipo, el lanzador inicia el servidor local y abre el cliente.

## Instalar y abrir en Windows 11

1. Descarga o clona este repositorio. Instala Godot 4.7 o posterior de 64 bits y MySQL 8. Ten a mano `Pack Habbo`, la carpeta de recursos que el juego usa para cargar avatares, muebles, sonidos y gráficos de los minijuegos.
2. Inicia MySQL con una base que tenga importado el esquema de Hitty. Copia `server.example.json` a `server.local.json` y completa los datos de conexión.
3. Abre PowerShell en la carpeta del repositorio y ejecuta este comando con las rutas de tu equipo.

```powershell
.\Abrir-Clasico.ps1 -Godot 'C:\Godot\Godot.exe' -Config .\server.local.json -Content 'C:\Hitty\Pack Habbo'
```

## Avance de la conversión de web a Godot

- **Core features:** 80%
- **UI and interface:** 60%
- **Animations and effects:** 65%
- **Wired and advanced features:** 45%
