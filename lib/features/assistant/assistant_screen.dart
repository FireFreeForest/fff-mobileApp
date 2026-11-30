import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';

import '../../core/network/api_exception.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/utils/date_format_utils.dart';
import '../../data/assistant_repository.dart';
import '../../models/assistant.dart';
import '../../shared/widgets/app_header.dart';
import '../../shared/widgets/surface_card.dart';
import 'assistant_markdown.dart';

class AssistantScreen extends StatefulWidget {
  const AssistantScreen({
    super.key,
    this.initialPrompt,
    this.promptRequestId,
  });

  final String? initialPrompt;
  final String? promptRequestId;

  @override
  State<AssistantScreen> createState() => _AssistantScreenState();
}

class _AssistantScreenState extends State<AssistantScreen> {
  final _inputController = TextEditingController();
  final _scrollController = ScrollController();

  AssistantAgent? _agent;
  List<AssistantThread> _threads = const [];
  AssistantThread? _activeThread;
  List<AssistantMessage> _messages = const [];

  bool _loading = true;
  bool _loadingMessages = false;
  bool _streaming = false;
  bool _unavailable = false;
  String? _error;
  String? _lastHandledPromptKey;
  String? _queuedPrompt;

  StreamSubscription<AssistantStreamEvent>? _streamSub;
  Timer? _cooldownTimer;
  int _cooldownSeconds = 0;
  int _streamGeneration = 0;

  static const _starterPrompts = <_StarterPrompt>[
    _StarterPrompt(
      icon: Icons.sensors_rounded,
      title: 'Ringkas status node',
      prompt:
          'Ringkas kondisi seluruh node saat ini beserta node yang statusnya offline atau berisiko.',
    ),
    _StarterPrompt(
      icon: Icons.local_fire_department_outlined,
      title: 'Analisis risiko & asap',
      prompt:
          'Node mana yang memiliki kadar asap atau suhu tertinggi hari ini, dan apa tingkat risikonya?',
    ),
    _StarterPrompt(
      icon: Icons.battery_alert_rounded,
      title: 'Kesehatan baterai & WiFi',
      prompt:
          'Periksa persentase baterai, tegangan, sinyal WiFi (RSSI), dan versi firmware seluruh perangkat.',
    ),
    _StarterPrompt(
      icon: Icons.history_rounded,
      title: 'Kejadian 24 jam terakhir',
      prompt:
          'Rangkum seluruh kejadian atau peringatan yang muncul dalam 24 jam terakhir beserta penyebabnya.',
    ),
  ];

  @override
  void initState() {
    super.initState();
    _bootstrap();
  }

  String? _buildPromptKey(String? prompt, String? requestId) {
    final trimmed = prompt?.trim();
    if (trimmed == null || trimmed.isEmpty) return null;
    return '${requestId ?? ''}|$trimmed';
  }

  @override
  void didUpdateWidget(covariant AssistantScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    final incoming = widget.initialPrompt?.trim();
    final key = _buildPromptKey(incoming, widget.promptRequestId);
    if (incoming == null || key == null) {
      _lastHandledPromptKey = null;
      return;
    }
    if (key != _lastHandledPromptKey) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _handleIncomingPrompt(incoming, key);
      });
    }
  }

  @override
  void dispose() {
    _streamSub?.cancel();
    _cooldownTimer?.cancel();
    _inputController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _bootstrap() async {
    setState(() {
      _loading = true;
      _error = null;
      _unavailable = false;
    });

    final repo = context.read<AssistantRepository>();
    try {
      final agentFuture = repo.getAgent();
      final threadsFuture = repo.listThreads();
      final agent = await agentFuture;
      final threads = await threadsFuture;
      if (!mounted) return;

      final incoming = _queuedPrompt ?? widget.initialPrompt?.trim();
      final incomingKey =
          _buildPromptKey(incoming, widget.promptRequestId) ??
          (incoming != null && incoming.isNotEmpty ? '|$incoming' : null);
      final hasIncoming = incoming != null && incoming.isNotEmpty;

      AssistantThread? initialThread;
      List<AssistantMessage> initialMessages = const [];

      if (!hasIncoming && threads.isNotEmpty) {
        initialThread = threads.first;
        try {
          initialMessages = await repo.listMessages(initialThread.id);
        } catch (_) {
          // Keep empty thread messages if Mastra has none persisted yet.
        }
      }

      if (!mounted) return;
      setState(() {
        _agent = agent;
        _threads = threads;
        _activeThread = initialThread;
        _messages = initialMessages;
        _loading = false;
        _queuedPrompt = null;
      });

      if (hasIncoming && incomingKey != null) {
        _handleIncomingPrompt(incoming, incomingKey);
      } else {
        _scrollToBottom(force: true);
      }
    } on ApiException catch (error) {
      if (!mounted) return;
      final isUnavailable =
          error.statusCode == 404 ||
          error.statusCode == 502 ||
          error.statusCode == 503;
      setState(() {
        _loading = false;
        _unavailable = isUnavailable;
        _error = isUnavailable
            ? 'Layanan asisten AI belum aktif pada server backend saat ini.'
            : error.message;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Gagal memuat asisten AI. Periksa koneksi lalu coba lagi.';
      });
    }
  }

  void _handleIncomingPrompt(String prompt, String key) {
    _lastHandledPromptKey = key;
    if (_loading) {
      _queuedPrompt = prompt;
      return;
    }
    if (_unavailable || _agent == null) return;
    if (_streaming || _cooldownSeconds > 0) {
      _inputController.value = TextEditingValue(
        text: prompt,
        selection: TextSelection.collapsed(offset: prompt.length),
      );
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _streaming
                ? 'Asisten sedang menjawab — pertanyaan disiapkan di kolom input.'
                : 'Tunggu $_cooldownSeconds detik — pertanyaan disiapkan di kolom input.',
          ),
        ),
      );
      return;
    }
    _startNewConversation();
    _sendMessage(promptOverride: prompt);
  }

  void _startNewConversation() {
    _cancelStream();
    setState(() {
      _activeThread = null;
      _messages = const [];
      _error = null;
    });
  }

  Future<void> _selectThread(AssistantThread thread) async {
    _cancelStream();
    setState(() {
      _activeThread = thread;
      _loadingMessages = true;
      _error = null;
    });
    try {
      final messages = await context
          .read<AssistantRepository>()
          .listMessages(thread.id);
      if (!mounted) return;
      setState(() {
        _messages = messages;
        _loadingMessages = false;
      });
      _scrollToBottom(force: true);
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() {
        _loadingMessages = false;
        _error = error.message;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loadingMessages = false;
        _error = 'Gagal memuat isi percakapan.';
      });
    }
  }

  Future<void> _sendMessage({String? promptOverride}) async {
    final prompt = (promptOverride ?? _inputController.text).trim();
    if (prompt.isEmpty || _streaming || _cooldownSeconds > 0) return;

    final repo = context.read<AssistantRepository>();
    final generation = ++_streamGeneration;
    if (promptOverride == null) {
      _inputController.clear();
    }
    FocusScope.of(context).unfocus();

    var thread = _activeThread;
    var usedLocalFallbackThread = false;
    final userMsg = AssistantMessage(
      id: 'local_user_${DateTime.now().microsecondsSinceEpoch}',
      role: AssistantRole.user,
      content: prompt,
      createdAt: DateTime.now().toUtc(),
    );
    final assistantId =
        'local_assistant_${DateTime.now().microsecondsSinceEpoch}';
    final placeholder = AssistantMessage(
      id: assistantId,
      role: AssistantRole.assistant,
      content: '',
      createdAt: DateTime.now().toUtc(),
      isStreaming: true,
    );

    setState(() {
      _error = null;
      _streaming = true;
      _messages = [..._messages, userMsg, placeholder];
    });
    _scrollToBottom(force: true);

    try {
      if (thread == null) {
        final suggestedTitle =
            prompt.length > 48 ? '${prompt.substring(0, 48)}...' : prompt;
        try {
          thread = await repo.createThread(title: suggestedTitle);
        } on ApiException catch (err) {
          if (err.isUnauthorized || err.isRateLimited) rethrow;
          usedLocalFallbackThread = true;
          thread = AssistantThread(
            id: repo.generateThreadId(),
            title: suggestedTitle,
            createdAt: DateTime.now().toUtc(),
            updatedAt: DateTime.now().toUtc(),
          );
        } catch (_) {
          // Mastra also creates the memory thread automatically during /stream.
          usedLocalFallbackThread = true;
          thread = AssistantThread(
            id: repo.generateThreadId(),
            title: suggestedTitle,
            createdAt: DateTime.now().toUtc(),
            updatedAt: DateTime.now().toUtc(),
          );
        }
        if (!mounted || generation != _streamGeneration) return;
        setState(() {
          _activeThread = thread;
          _threads = [
            thread!,
            ..._threads.where((existing) => existing.id != thread!.id),
          ];
        });
      }

      final activeThreadId = thread.id;
      final buffer = StringBuffer();
      var toolSteps = <AssistantToolStep>[];
      var finished = false;

      _streamSub = repo
          .streamReply(prompt: prompt, threadId: activeThreadId)
          .listen(
            (event) {
              if (!mounted || generation != _streamGeneration) return;
              if (event is AssistantTextDelta) {
                buffer.write(event.text);
                _updateStreamingMessage(
                  assistantId,
                  content: buffer.toString(),
                  toolSteps: toolSteps,
                );
                _scrollToBottom();
              } else if (event is AssistantToolCallEvent) {
                final existingIdx = event.callId != null
                    ? toolSteps.indexWhere((s) => s.callId == event.callId)
                    : -1;
                if (existingIdx == -1) {
                  toolSteps = [
                    ...toolSteps,
                    AssistantToolStep(
                      toolName: event.toolName,
                      callId: event.callId,
                      title: event.title,
                      status: AssistantToolStatus.running,
                    ),
                  ];
                  _updateStreamingMessage(
                    assistantId,
                    content: buffer.toString(),
                    toolSteps: toolSteps,
                  );
                } else if ((event.title?.trim().isNotEmpty ?? false) &&
                    (toolSteps[existingIdx].title?.trim().isEmpty ?? true)) {
                  toolSteps = [
                    for (var i = 0; i < toolSteps.length; i++)
                      if (i == existingIdx)
                        toolSteps[i].copyWith(title: event.title)
                      else
                        toolSteps[i],
                  ];
                  _updateStreamingMessage(
                    assistantId,
                    content: buffer.toString(),
                    toolSteps: toolSteps,
                  );
                }
              } else if (event is AssistantToolResultEvent) {
                toolSteps = _markToolDone(
                  toolSteps,
                  event.toolName,
                  event.callId,
                  isError: event.isError,
                );
                _updateStreamingMessage(
                  assistantId,
                  content: buffer.toString(),
                  toolSteps: toolSteps,
                );
              } else if (event is AssistantErrorEvent) {
                finished = true;
                _finalizeStreamingMessage(
                  assistantId,
                  content: buffer.isNotEmpty ? buffer.toString() : event.message,
                  toolSteps: toolSteps,
                  isError: buffer.isEmpty,
                );
              } else if (event is AssistantFinishEvent) {
                finished = true;
                final completedTools = _completeAllTools(toolSteps);
                final isEmptyAnswer = buffer.isEmpty && completedTools.isEmpty;
                _finalizeStreamingMessage(
                  assistantId,
                  content: isEmptyAnswer
                      ? 'Asisten tidak mengembalikan jawaban.'
                      : buffer.toString(),
                  toolSteps: completedTools,
                  isError: isEmptyAnswer,
                );
              }
            },
            onError: (Object err) async {
              finished = true;
              if (!mounted || generation != _streamGeneration) return;
              if (buffer.isEmpty &&
                  err is! ApiException &&
                  err is! TimeoutException) {
                // Fallback to non-streaming /generate if stream transport dropped early.
                try {
                  final text = await repo.generateReply(
                    prompt: prompt,
                    threadId: activeThreadId,
                  );
                  if (!mounted || generation != _streamGeneration) return;
                  _finalizeStreamingMessage(
                    assistantId,
                    content: text,
                    toolSteps: _completeAllTools(toolSteps),
                  );
                  return;
                } catch (fallbackErr) {
                  if (!mounted || generation != _streamGeneration) return;
                  _handleStreamError(
                    assistantId,
                    fallbackErr,
                    buffer.toString(),
                    discardThreadId:
                        usedLocalFallbackThread ? activeThreadId : null,
                  );
                  return;
                }
              }
              _handleStreamError(
                assistantId,
                err,
                buffer.toString(),
                discardThreadId:
                    usedLocalFallbackThread ? activeThreadId : null,
              );
            },
            cancelOnError: true,
            onDone: () async {
              if (!mounted || finished || generation != _streamGeneration) {
                return;
              }
              if (buffer.isEmpty && toolSteps.isEmpty) {
                // Retry once via /generate in case proxy closed an empty stream.
                try {
                  final text = await repo.generateReply(
                    prompt: prompt,
                    threadId: activeThreadId,
                  );
                  if (!mounted || generation != _streamGeneration) return;
                  _finalizeStreamingMessage(
                    assistantId,
                    content: text,
                    toolSteps: _completeAllTools(toolSteps),
                  );
                  return;
                } catch (err) {
                  if (!mounted || generation != _streamGeneration) return;
                  _handleStreamError(
                    assistantId,
                    err,
                    '',
                    discardThreadId:
                        usedLocalFallbackThread ? activeThreadId : null,
                  );
                  return;
                }
              }
              _finalizeStreamingMessage(
                assistantId,
                content: buffer.toString(),
                toolSteps: _completeAllTools(toolSteps),
              );
            },
          );
    } catch (err) {
      if (!mounted || generation != _streamGeneration) return;
      _handleStreamError(assistantId, err, '');
    }
  }

  void _handleStreamError(
    String assistantId,
    Object err,
    String partialContent, {
    String? discardThreadId,
  }) {
    var message = 'Gagal memproses respons asisten AI.';
    if (err is TimeoutException) {
      message = 'Respons asisten melebihi batas waktu. Coba lagi sebentar.';
    } else if (err is http.ClientException) {
      message = 'Koneksi ke server terputus. Periksa jaringan lalu coba lagi.';
    } else if (err is ApiException) {
      message = err.message;
      if (err.isRateLimited) {
        _startCooldown(err.retryAfterSeconds ?? 10);
      }
    }
    if (partialContent.isEmpty && discardThreadId != null && mounted) {
      setState(() {
        if (_activeThread?.id == discardThreadId) {
          _activeThread = null;
        }
        _threads = _threads.where((t) => t.id != discardThreadId).toList();
      });
    }
    _finalizeStreamingMessage(
      assistantId,
      content: partialContent.isNotEmpty ? partialContent : message,
      isError: partialContent.isEmpty,
    );
    if (partialContent.isNotEmpty && mounted) {
      setState(() => _error = message);
    }
  }

  void _startCooldown(int seconds) {
    final safeSeconds = seconds.clamp(1, 120);
    _cooldownTimer?.cancel();
    setState(() => _cooldownSeconds = safeSeconds);
    _cooldownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (_cooldownSeconds <= 1) {
        timer.cancel();
        setState(() => _cooldownSeconds = 0);
      } else {
        setState(() => _cooldownSeconds--);
      }
    });
  }

  void _cancelStream() {
    _streamGeneration++;
    _streamSub?.cancel();
    _streamSub = null;
    if (_streaming && mounted) {
      setState(() {
        _streaming = false;
        _messages = _messages.map((m) {
          if (!m.isStreaming) return m;
          return m.copyWith(
            isStreaming: false,
            content: m.content.isEmpty ? 'Permintaan dihentikan.' : m.content,
            toolSteps: _completeAllTools(m.toolSteps),
          );
        }).toList();
      });
    }
  }

  void _updateStreamingMessage(
    String id, {
    required String content,
    required List<AssistantToolStep> toolSteps,
  }) {
    setState(() {
      _messages = _messages
          .map(
            (m) => m.id == id
                ? m.copyWith(content: content, toolSteps: toolSteps)
                : m,
          )
          .toList();
    });
  }

  void _finalizeStreamingMessage(
    String id, {
    required String content,
    List<AssistantToolStep>? toolSteps,
    bool isError = false,
  }) {
    setState(() {
      _streaming = false;
      _messages = _messages
          .map(
            (m) => m.id == id
                ? m.copyWith(
                    content: content,
                    toolSteps: toolSteps ?? m.toolSteps,
                    isStreaming: false,
                    isError: isError,
                  )
                : m,
          )
          .toList();
    });
    _refreshThreadListSilently();
  }

  Future<void> _refreshThreadListSilently() async {
    try {
      final threads = await context.read<AssistantRepository>().listThreads();
      if (!mounted) return;
      setState(() {
        _threads = threads;
        if (_activeThread != null) {
          for (final t in threads) {
            if (t.id == _activeThread!.id) {
              _activeThread = t;
              break;
            }
          }
        }
      });
    } catch (_) {}
  }

  List<AssistantToolStep> _markToolDone(
    List<AssistantToolStep> steps,
    String toolName,
    String? callId, {
    bool isError = false,
  }) {
    final targetStatus =
        isError ? AssistantToolStatus.error : AssistantToolStatus.done;
    var updated = false;
    final next = steps.map((step) {
      if (!updated &&
          step.status == AssistantToolStatus.running &&
          ((callId != null && step.callId == callId) ||
              step.toolName == toolName)) {
        updated = true;
        return step.copyWith(status: targetStatus);
      }
      return step;
    }).toList();
    return next;
  }

  List<AssistantToolStep> _completeAllTools(List<AssistantToolStep> steps) {
    return steps
        .map(
          (step) => step.status == AssistantToolStatus.running
              ? step.copyWith(status: AssistantToolStatus.done)
              : step,
        )
        .toList();
  }

  bool get _isNearBottom {
    if (!_scrollController.hasClients) return true;
    final pos = _scrollController.position;
    return (pos.maxScrollExtent - pos.pixels) <= 120;
  }

  void _scrollToBottom({bool force = false}) {
    if (!force && !_isNearBottom) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollController.hasClients) return;
      _scrollController.animateTo(
        _scrollController.position.maxScrollExtent,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
    });
  }

  Future<List<AssistantThread>> _refreshThreads() async {
    final threads = await context.read<AssistantRepository>().listThreads();
    if (!mounted) return threads;
    setState(() {
      _threads = threads;
      if (_activeThread != null) {
        for (final t in threads) {
          if (t.id == _activeThread!.id) {
            _activeThread = t;
            break;
          }
        }
      }
    });
    return threads;
  }

  Future<void> _openThreadsSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheetContext) {
        return _ThreadsBottomSheet(
          threads: _threads,
          activeThreadId: _activeThread?.id,
          onRefresh: _refreshThreads,
          onSelect: (thread) {
            Navigator.of(sheetContext).pop();
            _selectThread(thread);
          },
          onNewChat: () {
            Navigator.of(sheetContext).pop();
            _startNewConversation();
          },
          onRename: _renameThread,
          onDelete: _deleteThread,
        );
      },
    );
  }

  Future<void> _renameThread(AssistantThread thread) async {
    final nextTitle = await showDialog<String>(
      context: context,
      builder: (_) => _RenameThreadDialog(initialTitle: thread.displayTitle),
    );
    if (nextTitle == null || nextTitle.isEmpty || !mounted) return;

    try {
      final updated = await context
          .read<AssistantRepository>()
          .renameThread(thread.id, nextTitle);
      if (mounted) {
        setState(() {
          _threads = _threads
              .map((t) => t.id == thread.id ? updated : t)
              .toList();
          if (_activeThread?.id == thread.id) {
            _activeThread = updated;
          }
        });
      }
    } on ApiException catch (err) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(err.message)),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Gagal mengubah judul percakapan.')),
      );
    }
  }

  Future<void> _deleteThread(AssistantThread thread) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Hapus percakapan?'),
        content: Text(
          'Riwayat "${thread.displayTitle}" akan dihapus dari memori asisten.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Batal'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Hapus'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    try {
      await context.read<AssistantRepository>().deleteThread(thread.id);
      if (mounted) {
        setState(() {
          _threads = _threads.where((t) => t.id != thread.id).toList();
          if (_activeThread?.id == thread.id) {
            _activeThread = null;
            _messages = const [];
          }
        });
      }
    } on ApiException catch (err) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(err.message)),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Gagal menghapus percakapan.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: SafeArea(
        child: Column(
        children: [
          AppHeader(
            title: 'Asisten AI',
            subtitle: _agent?.name ?? 'Analis telemetri & risiko kebakaran',
            actions: [
              IconButton(
                onPressed: _loading ? null : _openThreadsSheet,
                tooltip: 'Riwayat percakapan',
                icon: Badge(
                  isLabelVisible: _threads.isNotEmpty,
                  label: Text('${_threads.length}'),
                  backgroundColor: AppColors.primary,
                  textColor: Colors.white,
                  child: const Icon(Icons.forum_outlined),
                ),
              ),
              IconButton(
                onPressed: _loading ? null : _startNewConversation,
                tooltip: 'Percakapan baru',
                icon: const Icon(Icons.add_comment_outlined),
              ),
            ],
          ),
          _ThreadContextStrip(
            activeThread: _activeThread,
            threadCount: _threads.length,
            onOpenThreads: _openThreadsSheet,
            onNewChat: _startNewConversation,
          ),
          if (_cooldownSeconds > 0)
            Container(
              width: double.infinity,
              margin: const EdgeInsets.fromLTRB(
                AppSpacing.lg,
                AppSpacing.xs,
                AppSpacing.lg,
                0,
              ),
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.md,
                vertical: AppSpacing.sm,
              ),
              decoration: BoxDecoration(
                color: AppColors.warning.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
                border: Border.all(
                  color: AppColors.warning.withValues(alpha: 0.35),
                ),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.hourglass_top_rounded,
                    size: 18,
                    color: AppColors.warning,
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Text(
                      'Batas permintaan tercapai. Dapat mengirim lagi dalam $_cooldownSeconds detik.',
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          Expanded(
            child: _buildBody(context, theme, isDark),
          ),
          if (!_unavailable && (_agent != null || _messages.isNotEmpty))
            _buildComposer(context, theme, isDark),
        ],
      ),
      ),
    );
  }

  Widget _buildBody(BuildContext context, ThemeData theme, bool isDark) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_unavailable) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.xl),
          child: SurfaceCard(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.cloud_off_rounded,
                  size: 40,
                  color: AppColors.warning,
                ),
                const SizedBox(height: AppSpacing.md),
                Text(
                  'Asisten AI belum tersedia',
                  style: theme.textTheme.titleMedium,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  _error ??
                      'Layanan AI belum dikonfigurasi pada server backend.',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: context.appTextSecondary,
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: AppSpacing.lg),
                FilledButton.icon(
                  onPressed: _bootstrap,
                  icon: const Icon(Icons.refresh_rounded),
                  label: const Text('Coba lagi'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    if (_agent == null && _error != null && _messages.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.xl),
          child: SurfaceCard(
            padding: const EdgeInsets.all(AppSpacing.xl),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.error_outline_rounded,
                  size: 40,
                  color: AppColors.danger,
                ),
                const SizedBox(height: AppSpacing.md),
                Text(
                  'Gagal memuat Asisten AI',
                  style: theme.textTheme.titleMedium,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  _error!,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: context.appTextSecondary,
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: AppSpacing.lg),
                FilledButton.icon(
                  onPressed: _bootstrap,
                  icon: const Icon(Icons.refresh_rounded),
                  label: const Text('Coba lagi'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    if (_loadingMessages) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_messages.isEmpty) {
      return _buildWelcomeView(context, theme, isDark);
    }

    return ListView.separated(
      controller: _scrollController,
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.sm,
        AppSpacing.lg,
        AppSpacing.lg,
      ),
      itemCount: _messages.length + (_error != null ? 1 : 0),
      separatorBuilder: (_, _) => const SizedBox(height: AppSpacing.md),
      itemBuilder: (context, index) {
        if (index == _messages.length && _error != null) {
          return SurfaceCard(
            padding: const EdgeInsets.all(AppSpacing.md),
            child: Row(
              children: [
                const Icon(
                  Icons.error_outline_rounded,
                  color: AppColors.danger,
                  size: 18,
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Text(
                    _error!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: AppColors.danger,
                    ),
                  ),
                ),
              ],
            ),
          );
        }

        final message = _messages[index];
        return _MessageBubble(
          message: message,
          onCopy: message.content.trim().isEmpty
              ? null
              : () {
                  Clipboard.setData(ClipboardData(text: message.content));
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('Jawaban disalin ke papan klip.'),
                      duration: Duration(seconds: 2),
                    ),
                  );
                },
          onRetry:
              message.isError &&
                  index > 0 &&
                  !_streaming &&
                  _cooldownSeconds == 0
              ? () {
                  var prevUserIndex = -1;
                  for (var i = index - 1; i >= 0; i--) {
                    if (_messages[i].role == AssistantRole.user) {
                      prevUserIndex = i;
                      break;
                    }
                  }
                  if (prevUserIndex == -1) return;
                  final retryPrompt = _messages[prevUserIndex].content;
                  setState(() {
                    final next = [..._messages];
                    next.removeAt(index);
                    if (prevUserIndex == index - 1 &&
                        index - 1 == next.length - 1) {
                      next.removeAt(prevUserIndex);
                    }
                    _messages = next;
                  });
                  _sendMessage(promptOverride: retryPrompt);
                }
              : null,
        );
      },
    );
  }

  Widget _buildWelcomeView(BuildContext context, ThemeData theme, bool isDark) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.md,
        AppSpacing.lg,
        AppSpacing.lg,
      ),
      children: [
        if (_error != null) ...[
          SurfaceCard(
            padding: const EdgeInsets.all(AppSpacing.md),
            child: Row(
              children: [
                const Icon(
                  Icons.info_outline_rounded,
                  color: AppColors.warning,
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Text(_error!, style: theme.textTheme.bodySmall),
                ),
                TextButton(
                  onPressed: _bootstrap,
                  child: const Text('Muat ulang'),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.md),
        ],
        Container(
          padding: const EdgeInsets.all(AppSpacing.xl),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: isDark
                  ? [
                      AppColors.primary.withValues(alpha: 0.20),
                      context.appSurface,
                    ]
                  : [
                      AppColors.primary.withValues(alpha: 0.12),
                      context.appSurface,
                    ],
            ),
            borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
            border: Border.all(
              color: AppColors.primary.withValues(alpha: 0.28),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      color: AppColors.primary,
                      borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
                    ),
                    child: const Icon(
                      Icons.auto_awesome_rounded,
                      color: Colors.white,
                      size: 22,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Analis Cerdas Fire Free Forest',
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Terhubung ke data telemetri, status node, & kejadian real-time',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: context.appTextSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.md),
              Text(
                'Tanyakan apa saja mengenai kondisi lapangan, tren asap/suhu, kesehatan baterai & sinyal perangkat, atau rangkuman peringatan terbaru.',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: context.appTextSecondary,
                  height: 1.45,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.lg),
        Text(
          'MULAI CEPAT',
          style: theme.textTheme.labelMedium?.copyWith(
            color: context.appTextMuted,
            letterSpacing: 0.8,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        for (final starter in _starterPrompts) ...[
          SurfaceCard(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.md,
              vertical: AppSpacing.md,
            ),
            onTap: _cooldownSeconds > 0
                ? null
                : () => _sendMessage(promptOverride: starter.prompt),
            child: Row(
              children: [
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: AppColors.primary.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
                  ),
                  child: Icon(
                    starter.icon,
                    color: AppColors.primary,
                    size: 18,
                  ),
                ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        starter.title,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        starter.prompt,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: context.appTextSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: AppSpacing.xs),
                Icon(
                  Icons.arrow_forward_ios_rounded,
                  size: 14,
                  color: context.appTextMuted,
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
        ],
      ],
    );
  }

  Widget _buildComposer(BuildContext context, ThemeData theme, bool isDark) {
    final disabled = _loading || _cooldownSeconds > 0;
    return Container(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.sm,
        AppSpacing.lg,
        AppSpacing.md,
      ),
      decoration: BoxDecoration(
        color: context.appSurface,
        border: Border(
          top: BorderSide(
            color: isDark ? const Color(0xFF3E3D37) : AppColors.border,
          ),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: TextField(
              controller: _inputController,
              enabled: !disabled,
              minLines: 1,
              maxLines: 4,
              textCapitalization: TextCapitalization.sentences,
              textInputAction: TextInputAction.send,
              onSubmitted: (_) {
                if (!_streaming) _sendMessage();
              },
              decoration: InputDecoration(
                hintText: _streaming
                    ? 'Asisten sedang menjawab...'
                    : 'Tanyakan status node, asap, atau baterai...',
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.md,
                  vertical: 12,
                ),
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          if (_streaming)
            IconButton.filled(
              onPressed: _cancelStream,
              tooltip: 'Hentikan',
              style: IconButton.styleFrom(
                backgroundColor: AppColors.danger,
                foregroundColor: Colors.white,
              ),
              icon: const Icon(Icons.stop_rounded),
            )
          else
            IconButton.filled(
              onPressed: disabled ? null : () => _sendMessage(),
              tooltip: 'Kirim pertanyaan',
              style: IconButton.styleFrom(
                backgroundColor: AppColors.primary,
                foregroundColor: Colors.white,
              ),
              icon: const Icon(Icons.arrow_upward_rounded),
            ),
        ],
      ),
    );
  }
}

class _StarterPrompt {
  const _StarterPrompt({
    required this.icon,
    required this.title,
    required this.prompt,
  });

  final IconData icon;
  final String title;
  final String prompt;
}

class _ThreadContextStrip extends StatelessWidget {
  const _ThreadContextStrip({
    required this.activeThread,
    required this.threadCount,
    required this.onOpenThreads,
    required this.onNewChat,
  });

  final AssistantThread? activeThread;
  final int threadCount;
  final VoidCallback onOpenThreads;
  final VoidCallback onNewChat;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        0,
        AppSpacing.lg,
        AppSpacing.xs,
      ),
      child: Row(
        children: [
          Expanded(
            child: InkWell(
              onTap: onOpenThreads,
              borderRadius: BorderRadius.circular(AppSpacing.radiusPill),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.md,
                  vertical: 7,
                ),
                decoration: BoxDecoration(
                  color: context.appSurface,
                  borderRadius: BorderRadius.circular(AppSpacing.radiusPill),
                  border: Border.all(
                    color: isDark ? const Color(0xFF3E3D37) : AppColors.border,
                  ),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.chat_bubble_outline_rounded,
                      size: 14,
                      color: AppColors.primary,
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    Expanded(
                      child: Text(
                        activeThread?.displayTitle ?? 'Percakapan baru',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelMedium,
                      ),
                    ),
                    Icon(
                      Icons.keyboard_arrow_down_rounded,
                      size: 18,
                      color: context.appTextMuted,
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (activeThread != null) ...[
            const SizedBox(width: AppSpacing.xs),
            TextButton.icon(
              onPressed: onNewChat,
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
              ),
              icon: const Icon(Icons.add_rounded, size: 16),
              label: const Text('Baru'),
            ),
          ] else if (threadCount > 0) ...[
            const SizedBox(width: AppSpacing.xs),
            TextButton(
              onPressed: onOpenThreads,
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
              ),
              child: Text('$threadCount riwayat'),
            ),
          ],
        ],
      ),
    );
  }
}

class _MessageBubble extends StatelessWidget {
  const _MessageBubble({
    required this.message,
    this.onCopy,
    this.onRetry,
  });

  final AssistantMessage message;
  final VoidCallback? onCopy;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isUser = message.role == AssistantRole.user;

    if (isUser) {
      return Align(
        alignment: Alignment.centerRight,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: MediaQuery.of(context).size.width * 0.80,
          ),
          child: Container(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.lg,
              vertical: AppSpacing.md,
            ),
            decoration: BoxDecoration(
              color: AppColors.primary,
              borderRadius: const BorderRadius.only(
                topLeft: Radius.circular(AppSpacing.radiusMd),
                topRight: Radius.circular(AppSpacing.radiusMd),
                bottomLeft: Radius.circular(AppSpacing.radiusMd),
                bottomRight: Radius.circular(4),
              ),
            ),
            child: SelectableText(
              message.content,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: Colors.white,
                height: 1.42,
              ),
            ),
          ),
        ),
      );
    }

    return SurfaceCard(
      padding: const EdgeInsets.all(AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 22,
                height: 22,
                decoration: BoxDecoration(
                  color: (message.isError ? AppColors.danger : AppColors.primary)
                      .withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Icon(
                  message.isError
                      ? Icons.error_outline_rounded
                      : Icons.auto_awesome_rounded,
                  size: 13,
                  color: message.isError ? AppColors.danger : AppColors.primary,
                ),
              ),
              const SizedBox(width: AppSpacing.xs),
              Expanded(
                child: Text(
                  message.isError ? 'Gagal merespons' : 'Analis FFF',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: message.isError ? AppColors.danger : null,
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.xs),
              if (message.createdAt != null)
                Text(
                  formatWibTime(message.createdAt),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: context.appTextMuted,
                    fontSize: 11,
                  ),
                ),
              if (!message.isStreaming && onCopy != null) ...[
                const SizedBox(width: 4),
                InkWell(
                  onTap: onCopy,
                  borderRadius: BorderRadius.circular(6),
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Icon(
                      Icons.copy_rounded,
                      size: 14,
                      color: context.appTextMuted,
                    ),
                  ),
                ),
              ],
            ],
          ),
          if (message.toolSteps.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.sm),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final step in message.toolSteps)
                  _ToolStepChip(step: step),
              ],
            ),
          ],
          const SizedBox(height: AppSpacing.sm),
          if (message.isError)
            Text(
              message.content,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: AppColors.danger,
              ),
            )
          else
            AssistantMarkdown(
              data: message.content,
              isStreaming: message.isStreaming,
            ),
          if (message.isError && onRetry != null) ...[
            const SizedBox(height: AppSpacing.sm),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: onRetry,
                icon: const Icon(Icons.refresh_rounded, size: 16),
                label: const Text('Coba lagi'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _ToolStepChip extends StatelessWidget {
  const _ToolStepChip({required this.step});

  final AssistantToolStep step;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final color = switch (step.status) {
      AssistantToolStatus.running => AppColors.primary,
      AssistantToolStatus.done => AppColors.success,
      AssistantToolStatus.error => AppColors.danger,
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF2B2A25) : const Color(0xFFF0EDE6),
        borderRadius: BorderRadius.circular(AppSpacing.radiusPill),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (step.status == AssistantToolStatus.running)
            SizedBox(
              width: 10,
              height: 10,
              child: CircularProgressIndicator(
                strokeWidth: 1.6,
                color: color,
              ),
            )
          else
            Icon(
              step.status == AssistantToolStatus.done
                  ? Icons.check_circle_rounded
                  : Icons.warning_amber_rounded,
              size: 12,
              color: color,
            ),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              step.friendlyLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(
                color: context.appTextSecondary,
                fontSize: 11,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ThreadsBottomSheet extends StatefulWidget {
  const _ThreadsBottomSheet({
    required this.threads,
    required this.activeThreadId,
    required this.onRefresh,
    required this.onSelect,
    required this.onNewChat,
    required this.onRename,
    required this.onDelete,
  });

  final List<AssistantThread> threads;
  final String? activeThreadId;
  final Future<List<AssistantThread>> Function() onRefresh;
  final void Function(AssistantThread) onSelect;
  final VoidCallback onNewChat;
  final void Function(AssistantThread) onRename;
  final void Function(AssistantThread) onDelete;

  @override
  State<_ThreadsBottomSheet> createState() => _ThreadsBottomSheetState();
}

class _ThreadsBottomSheetState extends State<_ThreadsBottomSheet> {
  late List<AssistantThread> _threads = widget.threads;
  bool _refreshing = false;

  Future<void> _handleRefresh() async {
    if (_refreshing) return;
    setState(() => _refreshing = true);
    try {
      final latest = await widget.onRefresh();
      if (!mounted) return;
      setState(() {
        _threads = latest;
        _refreshing = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _refreshing = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Gagal menyegarkan riwayat percakapan.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.md,
        AppSpacing.lg,
        AppSpacing.xl,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Riwayat Percakapan',
                  style: theme.textTheme.titleMedium,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              IconButton(
                onPressed: _refreshing ? null : _handleRefresh,
                tooltip: 'Muat ulang riwayat',
                icon: _refreshing
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh_rounded),
              ),
              const SizedBox(width: AppSpacing.xs),
              FilledButton.icon(
                onPressed: widget.onNewChat,
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('Baru'),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          if (_threads.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.xl),
              child: Text(
                'Belum ada riwayat percakapan tersimpan.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: context.appTextSecondary,
                ),
              ),
            )
          else
            Flexible(
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: _threads.length,
                separatorBuilder: (_, _) =>
                    const SizedBox(height: AppSpacing.xs),
                itemBuilder: (context, index) {
                  final thread = _threads[index];
                  final selected = thread.id == widget.activeThreadId;
                  return ListTile(
                    selected: selected,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
                    ),
                    selectedTileColor:
                        AppColors.primary.withValues(alpha: 0.12),
                    leading: Icon(
                      selected
                          ? Icons.chat_bubble_rounded
                          : Icons.chat_bubble_outline_rounded,
                      color: selected ? AppColors.primary : null,
                    ),
                    title: Text(
                      thread.displayTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: thread.updatedAt != null || thread.createdAt != null
                        ? Text(
                            relativeTime(
                              thread.updatedAt ?? thread.createdAt,
                            ),
                          )
                        : null,
                    onTap: () => widget.onSelect(thread),
                    trailing: PopupMenuButton<String>(
                      onSelected: (action) {
                        Navigator.of(context).pop();
                        if (action == 'rename') {
                          widget.onRename(thread);
                        } else if (action == 'delete') {
                          widget.onDelete(thread);
                        }
                      },
                      itemBuilder: (_) => const [
                        PopupMenuItem(
                          value: 'rename',
                          child: Text('Ubah judul'),
                        ),
                        PopupMenuItem(
                          value: 'delete',
                          child: Text('Hapus'),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}

class _RenameThreadDialog extends StatefulWidget {
  const _RenameThreadDialog({required this.initialTitle});

  final String initialTitle;

  @override
  State<_RenameThreadDialog> createState() => _RenameThreadDialogState();
}

class _RenameThreadDialogState extends State<_RenameThreadDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialTitle);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Ubah judul percakapan'),
      content: TextField(
        controller: _controller,
        autofocus: true,
        textCapitalization: TextCapitalization.sentences,
        decoration: const InputDecoration(labelText: 'Judul'),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Batal'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_controller.text.trim()),
          child: const Text('Simpan'),
        ),
      ],
    );
  }
}
