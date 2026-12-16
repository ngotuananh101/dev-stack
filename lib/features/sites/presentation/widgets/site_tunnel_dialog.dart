import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:url_launcher/url_launcher_string.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_text_size.dart';
import '../../../../shared/widgets/app_button.dart';
import '../../../../shared/widgets/app_icon_button.dart';
import '../../../../shared/widgets/app_modal_header.dart';
import '../../../../shared/widgets/status_chip.dart';
import '../../../../shared/utils/app_dialogs.dart';
import '../../../../shared/utils/modal_sizing.dart';
import '../../../tunnels/domain/tunnel_model.dart';
import '../../../tunnels/domain/tunnel_session.dart';
import '../../../tunnels/presentation/widgets/create_tunnel_modal.dart';
import '../../../tunnels/presentation/widgets/tunnel_qr_modal.dart';
import '../../domain/site_model.dart';
import '../providers/sites_controller.dart';

/// A popup dialog that lets the user share a site via a tunnel.
///
/// - If no tunnel is configured/running for this site: shows "Start Quick
///   Tunnel (Cloudflare)" (creates and starts a quick tunnel for the site) and
///   "Configure Tunnel" (opens [CreateTunnelModal] pre-populated with the site's
///   domain and target port).
/// - If a tunnel exists and is running: shows active status, public URL (with
///   copy & open buttons), and QR code.
/// - If a tunnel exists and is stopped: shows "Start Tunnel" button.
class SiteTunnelDialog extends ConsumerStatefulWidget {
  final SiteModel site;

  const SiteTunnelDialog({super.key, required this.site});

  @override
  ConsumerState<SiteTunnelDialog> createState() => _SiteTunnelDialogState();
}

class _SiteTunnelDialogState extends ConsumerState<SiteTunnelDialog> {
  @override
  Widget build(BuildContext context) {
    final view = ref.watch(siteTunnelViewProvider);
    final tunnelsAsync = view.tunnels;
    final sessions = view.sessions;
    final dims = modalDimensions(context, ModalSize.md);

    return Dialog(
      backgroundColor: AppColors.surface,
      insetPadding: dims.insetPadding,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: AppColors.border),
      ),
      child: SizedBox(
        width: dims.width,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AppModalHeader(
              icon: LucideIcons.share2,
              title: 'Share ${widget.site.domain}',
              subtitle: 'Expose your local site to the internet via tunnels',
              onClose: () => Navigator.of(context).pop(),
            ),
            Padding(
              padding: const EdgeInsets.all(24),
              child: _buildContent(tunnelsAsync, sessions),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildContent(
    AsyncValue<List<TunnelModel>> tunnelsAsync,
    Map<int, TunnelSession> sessions,
  ) {
    return tunnelsAsync.when(
      data: (tunnels) {
        final siteTunnel = _findSiteTunnel(tunnels);

        if (siteTunnel == null) {
          return _buildNoTunnelState();
        }

        final session = sessions[siteTunnel.id];
        return _buildTunnelState(siteTunnel, session);
      },
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, st) => Center(
        child: Text(
          'Error loading tunnels: $e',
          style: const TextStyle(color: AppColors.textSecondary),
        ),
      ),
    );
  }

  TunnelModel? _findSiteTunnel(List<TunnelModel> tunnels) {
    for (final t in tunnels) {
      if (t.targetType == 'site' && t.targetSiteDomain == widget.site.domain) {
        return t;
      }
    }
    return null;
  }

  Widget _buildNoTunnelState() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppButton(
          label: 'Start Quick Tunnel (Cloudflare)',
          onPressed: _startQuickTunnel,
          icon: const Icon(
            LucideIcons.cloud,
            size: 16,
          ),
        ),
        const SizedBox(height: 12),
        AppButton(
          label: 'Configure Tunnel',
          style: AppButtonStyle.secondary,
          onPressed: _openConfigure,
          icon: const Icon(LucideIcons.settings, size: 16),
        ),
      ],
    );
  }

  Widget _buildTunnelState(TunnelModel tunnel, TunnelSession? session) {
    final status = session?.status ?? TunnelStatus.stopped;
    final isRunning = status == TunnelStatus.running;
    final isStopped = status == TunnelStatus.stopped;
    final isConnecting =
        status == TunnelStatus.connecting ||
        status == TunnelStatus.downloadingBinary;
    final hasError = status == TunnelStatus.error;
    final publicUrl = session?.publicUrl;

    List<Widget> body;

    if (hasError) {
      body = [
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Text(
            'Error: ${session?.errorMessage ?? 'Unknown error'}',
            style: const TextStyle(
              color: AppColors.error,
              fontSize: AppTextSize.xs,
            ),
          ),
        ),
      ];
    } else if (isConnecting) {
      body = [
        LinearProgressIndicator(
          value: session?.downloadProgress,
          backgroundColor: AppColors.border,
          color: AppColors.accent,
        ),
        const SizedBox(height: 4),
        Text(
          status == TunnelStatus.downloadingBinary
              ? 'Downloading tunnel binary...'
              : 'Connecting...',
          style: const TextStyle(
            color: AppColors.textSecondary,
            fontSize: AppTextSize.xs,
          ),
        ),
      ];
    } else if (publicUrl != null && isRunning) {
      body = [_buildUrlRow(publicUrl)];
    } else if (isRunning) {
      // A token tunnel with no custom domain is reachable, but only the
      // provider dashboard knows on which hostname.
      body = [
        const Text(
          'Connected (route set in provider dashboard)',
          style: TextStyle(
            color: AppColors.textSecondary,
            fontSize: AppTextSize.xs,
          ),
        ),
      ];
    } else {
      body = [
        const Text(
          'Not running',
          style: TextStyle(
            color: AppColors.textSecondary,
            fontSize: AppTextSize.xs,
          ),
        ),
      ];
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            _buildStatusChip(status),
            const SizedBox(width: 8),
            Icon(
              tunnel.provider.toLowerCase() == 'ngrok'
                  ? LucideIcons.zap
                  : LucideIcons.cloud,
              size: 14,
              color: AppColors.textSecondary,
            ),
          ],
        ),
        const SizedBox(height: 12),
        ...body,
        const SizedBox(height: 12),
        _buildActions(tunnel, session, isStopped, isConnecting, hasError),
      ],
    );
  }

  Widget _buildStatusChip(TunnelStatus status) {
    StatusType type;
    String label;
    switch (status) {
      case TunnelStatus.stopped:
        type = StatusType.stopped;
        label = 'Stopped';
        break;
      case TunnelStatus.downloadingBinary:
        type = StatusType.restarting;
        label = 'Downloading';
        break;
      case TunnelStatus.connecting:
        type = StatusType.restarting;
        label = 'Connecting';
        break;
      case TunnelStatus.running:
        type = StatusType.stable;
        label = 'Running';
        break;
      case TunnelStatus.error:
        type = StatusType.warning;
        label = 'Error';
        break;
    }
    return StatusChip(type: type, label: label);
  }

  Widget _buildUrlRow(String url) {
    return Row(
      children: [
        Expanded(
          child: SelectableText(
            url,
            style: const TextStyle(
              color: AppColors.primary,
              fontSize: AppTextSize.xs,
            ),
          ),
        ),
        const SizedBox(width: 8),
        _urlIconButton(
          tooltip: 'Copy',
          icon: LucideIcons.copy,
          onPressed: () {
            Clipboard.setData(ClipboardData(text: url));
            AppDialogs.showToast(context, 'Public URL copied to clipboard');
          },
        ),
        const SizedBox(width: 4),
        _urlIconButton(
          tooltip: 'Open in Browser',
          icon: LucideIcons.externalLink,
          onPressed: () {
            launchUrlString(url, mode: LaunchMode.externalApplication);
          },
        ),
        const SizedBox(width: 4),
        _urlIconButton(
          tooltip: 'QR Code',
          icon: LucideIcons.qrCode,
          onPressed: () => _showQr(url),
        ),
      ],
    );
  }

  void _showQr(String url) {
    showDialog(
      context: context,
      builder: (context) => Center(
        child: TunnelQrModal(tunnelName: widget.site.domain, publicUrl: url),
      ),
    );
  }

  Widget _buildActions(
    TunnelModel tunnel,
    TunnelSession? session,
    bool isStopped,
    bool isConnecting,
    bool hasError,
  ) {
    final actions = ref.read(siteTunnelActionsProvider);
    return Row(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        if (isStopped || hasError)
          AppButton(
            label: 'Start Tunnel',
            style: AppButtonStyle.success,
            icon: const Icon(LucideIcons.play, size: 14),
            onPressed: () => actions.start(tunnel),
          )
        else if (isConnecting)
          AppButton(
            label: 'Cancel',
            style: AppButtonStyle.danger,
            icon: const Icon(LucideIcons.x, size: 14),
            onPressed: () => actions.cancelStart(tunnel.id),
          )
        else
          AppButton(
            label: 'Stop',
            style: AppButtonStyle.danger,
            icon: const Icon(LucideIcons.square, size: 14),
            onPressed: () => actions.stop(tunnel.id),
          ),
      ],
    );
  }

  Widget _urlIconButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback onPressed,
  }) {
    return AppIconButton(
      icon: icon,
      onPressed: onPressed,
      tooltip: tooltip,
      color: AppColors.textSecondary,
      size: AppIconButtonSize.sm,
    );
  }

  void _startQuickTunnel() async {
    // Resolve the actions while the dialog is alive: after the first await the
    // widget (and its `ref`) may be disposed, so a later `ref.read` would
    // throw. Save, refresh and start all go through this one captured handle.
    final actions = ref.read(siteTunnelActionsProvider);

    final tunnel = TunnelModel(
      name: widget.site.domain,
      provider: 'cloudflare',
      targetType: 'site',
      targetSiteDomain: widget.site.domain,
      // Drivers route site tunnels to the webserver HTTP port (80) with the
      // site's Host header; the cached FastCGI phpPort must not be used here.
      targetPort: 80,
      createdAt: DateTime.now(),
    );

    // The persisted row is what start must receive. A throw from save aborts
    // here: nothing is refreshed or started.
    final savedTunnel = await actions.save(tunnel);

    // Refresh the tunnels stream so the newly saved tunnel is picked up.
    actions.refresh();

    // A thrown start aborts before the close; a normal return only means the
    // start attempt settled (the reported status may still be `error`).
    await actions.start(savedTunnel);

    if (mounted) {
      Navigator.of(context).pop();
    }
  }

  void _openConfigure() {
    showDialog(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.5),
      builder: (context) => Center(
        child: CreateTunnelModal(
          initialTunnel: TunnelModel(
            name: widget.site.domain,
            provider: 'cloudflare',
            targetType: 'site',
            targetSiteDomain: widget.site.domain,
            targetPort: 80,
          ),
        ),
      ),
    );
  }
}
