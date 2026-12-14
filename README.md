# Hitty Clásico

Versión de escritorio del hotel clásico. Al iniciar sesión o crear una cuenta, entras directamente al navegador de salas. Puedes visitar y crear salas, chatear, usar el catálogo y el inventario, añadir amigos y jugar a SnowStorm, BattleBall y Lido Diving.

El cliente y el servidor de juego corren en Godot con GDScript. MySQL guarda las cuentas y las salas. Para jugar en el mismo equipo, el lanzador inicia el servidor local y abre el cliente.

## Instalar y abrir en Windows 11

1. Descarga o clona este repositorio. Instala Godot 4.7 o posterior de 64 bits y MySQL 8. Descarga [Pack Habbo](https://github.com/blaxells-zlipper/godothabbo/releases/download/pack-habbo-v1/Pack-Habbo.zip) y extrae la carpeta `Pack Habbo` junto a `Abrir-Clasico.ps1`. Si quieres los sonidos de Trax, extrae también [Pack Habbo Trax](https://github.com/blaxells-zlipper/godothabbo/releases/download/pack-habbo-v1/Pack-Habbo-Trax.zip) en el mismo lugar.
2. En MySQL Workbench, crea una base vacía, selecciónala y ejecuta [schema.sql](schema.sql). Copia `server.example.json` a `server.local.json` y completa los datos de conexión.
3. Abre PowerShell en la carpeta del repositorio y ejecuta este comando con la ruta de tu instalación de Godot.

```powershell
.\Abrir-Clasico.ps1 -Godot 'C:\Godot\Godot.exe' -Config .\server.local.json
```

El cliente carga los recursos locales de `Pack Habbo/cdm.habbo.be/assets` y `Pack Habbo/nitro.habbo.be/assets`. Si guardaste el paquete en otra carpeta, indica su ruta con `-Content`.

`schema.sql` crea solo las tablas. Las cuentas, las salas y los catálogos empiezan vacíos. Para probar un hotel clásico con contenido, carga aparte la configuración y los catálogos de tu instalación.

## Avance de la conversión de web a Godot

- **Core features:** 80%
- **UI and interface:** 60%
- **Animations and effects:** 65%
- **Wired and advanced features:** 45%
