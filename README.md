# OBS DistroAV — unified multi-GPU Docker image

A single OBS Studio container for **Unraid and standard Docker hosts**. The primary Unraid deployment method is a native Unraid Docker container template (XML), not Docker Compose. The image includes Intel and AMD graphics userspace libraries, while NVIDIA's proprietary driver libraries are supplied by the host's NVIDIA Container Toolkit. GPU devices are exposed at runtime, so one container can see multiple GPU vendors at once (for example, Intel Quick Sync plus NVIDIA NVENC).

Repository: <https://github.com/SingularityPotato/obs-distroav>

## Included software

- Ubuntu 24.04, amd64
- OBS Studio from the official OBS Project PPA; the build fails unless OBS is **32.0 or newer**
- DistroAV 6.2.2 (Linux amd64 package, checksum verified)
- NDI 6 Runtime, installed using DistroAV's upstream `libndi-get.sh` helper from `Install_NDI_SDK_v6_Linux.tar.gz`
- Aitum Stream Suite 1.2.6 (Linux amd64 package, checksum verified against the official release and the package supplied for this build)
- Intel media/QSV/VAAPI and oneAPI userspace libraries
- AMD Mesa, VAAPI and Vulkan userspace libraries
- NVIDIA runtime support through host-injected NVIDIA driver libraries
- LXQt desktop, Xorg with Xvfb fallback, VNC and noVNC
- D-Bus, Avahi and mDNS support for NDI discovery

The Aitum and DistroAV packages are amd64 packages, so the GHCR workflow publishes `linux/amd64` images.

## Unraid installation (native Docker template)

**Unraid does not natively use Docker Compose.** This repository includes an Unraid container template at [`templates/obs-distroav.xml`](templates/obs-distroav.xml). The template uses Unraid's normal Docker UI and provides one container configuration for Intel, AMD, NVIDIA, or mixed-vendor GPUs.

### Install the template

1. Copy `templates/obs-distroav.xml` from this repository to `/boot/config/plugins/dockerMan/templates-user/my-obs-distroav.xml` on your Unraid flash device. You can do this through the flash share over SMB or from the Unraid terminal.
2. Open **Docker** in the Unraid WebGUI and select **Add Container**.
3. Select **my-obs-distroav** from the User Templates list.
4. Confirm the image is `ghcr.io/singularitypotato/obs-distroav:latest`.
5. Keep **Network Type: host**. Host networking is used for NDI discovery and Avahi/mDNS.
6. Confirm the appdata mapping is `/mnt/user/appdata/obs-distroav` on the host to `/config` in the container.
7. Set a non-empty `VNC_PASSWORD`, then click **Apply**.

After the container starts, open `http://UNRAID-IP:6081/vnc.html`. Direct VNC is available on TCP port `5900`. With host networking, these ports are bound directly on the Unraid host; make sure they are not already in use and do not expose unauthenticated VNC to the public internet.

### GPU configuration

The same image and Unraid template support multiple GPU vendors at the same time. You do not select a GPU vendor at build time.

**Intel and/or AMD:** Keep the `/dev/dri` Device mapping in the template. Set `VIDEO_GID` and `RENDER_GID` to the numeric group IDs that own the host's DRM device nodes. On Unraid, open a terminal and run:

```bash
stat -c '%g %n' /dev/dri/card* /dev/dri/renderD*
```

Use the GID shown for the card device as `VIDEO_GID`, and the GID shown for the render node as `RENDER_GID`. These values vary by host; the template defaults are examples, not guaranteed Unraid values.

**NVIDIA:** Install and configure the Unraid NVIDIA Driver plugin / NVIDIA Container Toolkit for your Unraid version. In the container template, switch to **Advanced View** and enter the following in **Extra Parameters**:

```text
--runtime=nvidia
```

Keep the template variables `NVIDIA_VISIBLE_DEVICES=all` and `NVIDIA_DRIVER_CAPABILITIES=compute,video,utility,graphics,display`. You can replace `all` with a specific GPU UUID if you want to restrict the container to one NVIDIA GPU.

**Intel + NVIDIA (or AMD + NVIDIA):** Keep the `/dev/dri` Device mapping and also add `--runtime=nvidia` to **Extra Parameters**. This exposes both the DRM devices and NVIDIA devices to the same container. Do not remove `/dev/dri` on a mixed Intel/AMD + NVIDIA system. For an NVIDIA-only host with no `/dev/dri`, remove the `/dev/dri` Device mapping.

The image does not contain NVIDIA kernel or proprietary driver packages. The host NVIDIA runtime injects the driver libraries that match the installed host driver. Intel/AMD userspace libraries are included in the image.

### Appdata and permissions

The template defaults to:

- Host path: `/mnt/user/appdata/obs-distroav`
- Container path: `/config`
- `PUID=99`, `PGID=100` (common Unraid `nobody:users` ownership)

The container stores OBS profiles, scenes and settings under `/config/obs-studio`. `FIX_CONFIG_PERMISSIONS=1` recursively sets the mounted config directory to `PUID:PGID` at startup. Set it to `0` if you manage ownership yourself.

### Installing updates

Use the **Check for Updates** / **Force Update** controls on Unraid's Docker page to pull the latest published image. Your `/config` appdata mapping preserves OBS profiles and scenes when the container is recreated.

## Optional Compose examples (non-Unraid Docker hosts)

Unraid users should use the XML template above. For ordinary Docker Engine hosts that use Compose, optional example files are provided under `examples/docker-compose/`:

- `compose.yml`: base service configuration
- `compose.dri.yml`: Intel/AMD `/dev/dri` device access
- `compose.nvidia.yml`: NVIDIA device reservation and environment
- `.env.example`: sample environment settings

For Intel/AMD plus NVIDIA on a standard Docker Compose host:

```bash
cd examples/docker-compose && cp .env.example .env && docker compose -f compose.yml -f compose.dri.yml -f compose.nvidia.yml up -d
```

Compose GPU reservations require a compatible Docker Engine / NVIDIA Container Toolkit installation. The Docker Compose examples are not required for Unraid deployment.

## Persistent OBS configuration

The container sets `XDG_CONFIG_HOME=/config`, so OBS stores profiles, scenes and settings under `/config/obs-studio`. The startup script detects the previous repository's layout (where the contents of `obs-studio` were mounted directly at the host config directory) and moves those root-level OBS configuration files into `/config/obs-studio` on first startup, preserving existing scenes and profiles.

## Local image build

```bash
docker build -t obs-distroav:local .
```

Then use the local image name in your Docker run command or local Docker management tool. The Unraid template normally pulls the published GHCR image.

## Image publishing

`.github/workflows/build.yml` builds one `linux/amd64` image and publishes these tags to GHCR when changes are pushed to `main`:

- `ghcr.io/singularitypotato/obs-distroav:latest`
- `ghcr.io/singularitypotato/obs-distroav:main`
- `ghcr.io/singularitypotato/obs-distroav:sha-<commit>`

The workflow uses the repository's `GITHUB_TOKEN`; the repository Actions settings must allow the workflow to publish packages.

## Diagnostics

Set `DEBUG=1` in the Unraid template for extra startup logging. Inside the container, inspect `/tmp/xorg.log`, run `vainfo` for VA-API visibility, and run `nvidia-smi` when the NVIDIA runtime is enabled.

## License

MIT for this repository's code. OBS Studio, DistroAV, Aitum Stream Suite, NDI and other third-party components are separately licensed by their respective owners.
