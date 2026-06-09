import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import 'droppoint_theme.dart';

/// App brand blue (matches `kBrandBlue` in main.dart).
const Color _kBrandBlue = Color(0xFF73ADD2);
const Color _kBrandDark = Color(0xFF0C2F56);

/// Firestore data model:
///
/// `chats/{chatId}`
///   - `chat_id`         (string)  same as doc id, format `{userId}_{stationId}`
///   - `user_id`         (string)  customer's firebase uid
///   - `user_name`       (string)  cached for the list screen
///   - `user_profile`    (string)  optional avatar url
///   - `station_id`      (string)  station doc id
///   - `station_name`    (string)  cached for the list screen
///   - `station_image`   (string)  cached image url
///   - `participants`    (array)   [userId, stationId] for query/permissions
///   - `last_message`    (string)
///   - `last_message_at` (timestamp)
///   - `last_sender`     ('user' | 'admin')
///   - `user_unread`     (number)
///   - `admin_unread`    (number)
///   - `created_at`      (timestamp)
///
/// `chats/{chatId}/messages/{messageId}`
///   - `text`        (string)
///   - `sender_id`   (string)
///   - `sender_role` ('user' | 'admin')
///   - `created_at`  (timestamp)
///   - `read`        (bool)
class ChatService {
  ChatService._();

  static String chatIdFor(String userId, String stationId) =>
      '${userId}_$stationId';

  static Future<DocumentReference<Map<String, dynamic>>> openOrCreateChat({
    required String userId,
    required String userName,
    String? userProfile,
    required String stationId,
    required String stationName,
    String? stationImage,
  }) async {
    final chatId = chatIdFor(userId, stationId);
    final ref = FirebaseFirestore.instance.collection('chats').doc(chatId);
    final snap = await ref.get();
    if (!snap.exists) {
      await ref.set({
        'chat_id': chatId,
        'user_id': userId,
        'user_name': userName,
        'user_profile': userProfile ?? '',
        'station_id': stationId,
        'station_name': stationName,
        'station_image': stationImage ?? '',
        'participants': [userId, stationId],
        'last_message': '',
        'last_message_at': FieldValue.serverTimestamp(),
        'last_sender': '',
        'user_unread': 0,
        'admin_unread': 0,
        'created_at': FieldValue.serverTimestamp(),
      });
    }
    return ref;
  }

  static Future<void> sendMessage({
    required String chatId,
    required String text,
    required String senderId,
    required String senderRole,
  }) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;

    final chatRef = FirebaseFirestore.instance.collection('chats').doc(chatId);
    final messagesRef = chatRef.collection('messages');

    await messagesRef.add({
      'text': trimmed,
      'sender_id': senderId,
      'sender_role': senderRole,
      'created_at': FieldValue.serverTimestamp(),
      'read': false,
    });

    final unreadField = senderRole == 'user' ? 'admin_unread' : 'user_unread';
    await chatRef.update({
      'last_message': trimmed,
      'last_message_at': FieldValue.serverTimestamp(),
      'last_sender': senderRole,
      unreadField: FieldValue.increment(1),
    });
  }

  static Future<void> markChatRead({
    required String chatId,
    required String role,
  }) async {
    final chatRef = FirebaseFirestore.instance.collection('chats').doc(chatId);
    final field = role == 'user' ? 'user_unread' : 'admin_unread';
    await chatRef.update({field: 0});
  }
}

class UserMessagesListScreen extends StatelessWidget {
  const UserMessagesListScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      return const Scaffold(
        body: Center(child: Text('Please sign in to use messages.')),
      );
    }

    return Scaffold(
      backgroundColor: const Color(0xFFF3F7FB),
      body: SafeArea(
        child: Column(
          children: [
            Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              decoration: const BoxDecoration(
                gradient: DPGradients.heroCard,
                borderRadius: BorderRadius.vertical(bottom: Radius.circular(22)),
                boxShadow: [
                  BoxShadow(
                    color: Color(0x220C2F56),
                    blurRadius: 12,
                    offset: Offset(0, 4),
                  ),
                ],
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Messages',
                      style: DPText.h2(color: Colors.white),
                    ),
                  ),
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: Colors.white.withOpacity(0.22),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: Colors.white30),
                    ),
                    child: const Icon(
                      Icons.edit_outlined,
                      color: Colors.white,
                      size: 20,
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                stream: FirebaseFirestore.instance
                    .collection('chats')
                    .where('user_id', isEqualTo: user.uid)
                    .snapshots(),
                builder: (context, snapshot) {
                  if (snapshot.connectionState == ConnectionState.waiting) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  final docs = snapshot.data?.docs ?? [];
                  final sorted = [...docs];
                  sorted.sort((a, b) {
                    final aTime = a.data()['last_message_at'];
                    final bTime = b.data()['last_message_at'];
                    final aDt = aTime is Timestamp ? aTime.toDate() : DateTime.fromMillisecondsSinceEpoch(0);
                    final bDt = bTime is Timestamp ? bTime.toDate() : DateTime.fromMillisecondsSinceEpoch(0);
                    return bDt.compareTo(aDt);
                  });
                  if (sorted.isEmpty) {
                    return _buildEmptyState();
                  }
                  return ListView.separated(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                    itemCount: sorted.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 4),
                    itemBuilder: (context, i) {
                      final doc = sorted[i];
                      final data = doc.data();
                      return _ConversationTile(
                        chatId: doc.id,
                        stationName: data['station_name']?.toString() ?? 'Station',
                        stationImage: data['station_image']?.toString() ?? '',
                        lastMessage: data['last_message']?.toString() ?? '',
                        lastSender: data['last_sender']?.toString() ?? '',
                        lastMessageAt:
                            (data['last_message_at'] is Timestamp)
                                ? (data['last_message_at'] as Timestamp).toDate()
                                : null,
                        unreadCount: (data['user_unread'] as num?)?.toInt() ?? 0,
                        onTap: () {
                          Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => ChatScreen(
                                chatId: doc.id,
                                stationName:
                                    data['station_name']?.toString() ?? 'Station',
                                stationImage:
                                    data['station_image']?.toString() ?? '',
                                role: 'user',
                              ),
                            ),
                          );
                        },
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyState() {
    return Padding(
      padding: const EdgeInsets.all(40),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            width: 96,
            height: 96,
            decoration: BoxDecoration(
              color: _kBrandBlue.withOpacity(0.15),
              shape: BoxShape.circle,
            ),
            child: const Icon(Icons.chat_bubble_outline_rounded,
                size: 48, color: _kBrandDark),
          ),
          const SizedBox(height: 18),
          const Text(
            'No conversations yet',
            style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w800,
              color: Colors.black87,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'Start a chat from a station\'s detail to ask questions about pricing, deliveries, or anything else.',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: Colors.black.withOpacity(0.55),
              fontSize: 13,
              height: 1.5,
            ),
          ),
        ],
      ),
    );
  }
}

class _ConversationTile extends StatelessWidget {
  const _ConversationTile({
    required this.chatId,
    required this.stationName,
    required this.stationImage,
    required this.lastMessage,
    required this.lastSender,
    required this.lastMessageAt,
    required this.unreadCount,
    required this.onTap,
  });

  final String chatId;
  final String stationName;
  final String stationImage;
  final String lastMessage;
  final String lastSender;
  final DateTime? lastMessageAt;
  final int unreadCount;
  final VoidCallback onTap;

  String _formatTime(DateTime dt) {
    final now = DateTime.now();
    final diff = now.difference(dt);
    if (diff.inMinutes < 1) return 'now';
    if (diff.inHours < 1) return '${diff.inMinutes}m';
    if (diff.inDays < 1) return '${diff.inHours}h';
    if (diff.inDays < 7) return '${diff.inDays}d';
    return '${dt.month}/${dt.day}';
  }

  @override
  Widget build(BuildContext context) {
    final hasUnread = unreadCount > 0;
    final preview = lastMessage.isEmpty
        ? 'Start chatting…'
        : (lastSender == 'user' ? 'You: $lastMessage' : lastMessage);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: DPCard(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        radius: 18,
        onTap: onTap,
        child: Row(
            children: [
              _StationAvatar(imageUrl: stationImage, size: 56),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            stationName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight:
                                  hasUnread ? FontWeight.w800 : FontWeight.w700,
                              color: Colors.black87,
                            ),
                          ),
                        ),
                        if (lastMessageAt != null) ...[
                          const SizedBox(width: 8),
                          Text(
                            _formatTime(lastMessageAt!),
                            style: TextStyle(
                              fontSize: 12,
                              color: hasUnread
                                  ? _kBrandDark
                                  : Colors.black.withOpacity(0.45),
                              fontWeight: hasUnread
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            preview,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              color: hasUnread
                                  ? Colors.black87
                                  : Colors.black.withOpacity(0.55),
                              fontWeight: hasUnread
                                  ? FontWeight.w600
                                  : FontWeight.w500,
                            ),
                          ),
                        ),
                        if (hasUnread) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 7, vertical: 2),
                            constraints: const BoxConstraints(minWidth: 22),
                            decoration: const BoxDecoration(
                              color: _kBrandDark,
                              shape: BoxShape.circle,
                            ),
                            child: Text(
                              unreadCount > 99 ? '99+' : '$unreadCount',
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 11,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
    );
  }
}

class _StationAvatar extends StatelessWidget {
  const _StationAvatar({required this.imageUrl, this.size = 48});

  final String imageUrl;
  final double size;

  @override
  Widget build(BuildContext context) {
    final hasImage = imageUrl.isNotEmpty && imageUrl.startsWith('http');
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: _kBrandDark,
        border: Border.all(color: Colors.white, width: 2),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.08),
            blurRadius: 8,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: ClipOval(
        child: hasImage
            ? Image.network(
                imageUrl,
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) => const Icon(
                  Icons.water_drop,
                  color: Colors.white,
                  size: 22,
                ),
              )
            : const Icon(Icons.water_drop, color: Colors.white, size: 22),
      ),
    );
  }
}

class ChatScreen extends StatefulWidget {
  const ChatScreen({
    super.key,
    required this.chatId,
    required this.stationName,
    required this.stationImage,
    required this.role,
  });

  final String chatId;
  final String stationName;
  final String stationImage;

  /// 'user' for customer-side, 'admin' for station-admin-side.
  final String role;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _PendingMessage {
  _PendingMessage({
    required this.tempId,
    required this.text,
    required this.status,
  });

  final String tempId;
  final String text;

  /// 'sending' | 'failed'
  String status;
}

class _ChatScreenState extends State<ChatScreen> {
  final TextEditingController _input = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final List<_PendingMessage> _pending = [];

  @override
  void initState() {
    super.initState();
    ChatService.markChatRead(chatId: widget.chatId, role: widget.role)
        .catchError((_) {});
  }

  @override
  void dispose() {
    _input.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;
    final text = _input.text.trim();
    if (text.isEmpty) return;

    final tempId =
        'local_${DateTime.now().microsecondsSinceEpoch}_${_pending.length}';
    final pending =
        _PendingMessage(tempId: tempId, text: text, status: 'sending');
    setState(() {
      _pending.add(pending);
      _input.clear();
    });

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          0,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
      }
    });

    try {
      await ChatService.sendMessage(
        chatId: widget.chatId,
        text: text,
        senderId: user.uid,
        senderRole: widget.role,
      );
      if (!mounted) return;
      setState(() {
        _pending.removeWhere((p) => p.tempId == tempId);
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        pending.status = 'failed';
      });
    }
  }

  Future<void> _retry(_PendingMessage msg) async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;
    setState(() => msg.status = 'sending');
    try {
      await ChatService.sendMessage(
        chatId: widget.chatId,
        text: msg.text,
        senderId: user.uid,
        senderRole: widget.role,
      );
      if (!mounted) return;
      setState(() {
        _pending.removeWhere((p) => p.tempId == msg.tempId);
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => msg.status = 'failed');
    }
  }

  void _discard(_PendingMessage msg) {
    setState(() {
      _pending.removeWhere((p) => p.tempId == msg.tempId);
    });
  }

  @override
  Widget build(BuildContext context) {
    final myUid = FirebaseAuth.instance.currentUser?.uid ?? '';

    return Scaffold(
      backgroundColor: const Color(0xFFF3F7FB),
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        foregroundColor: Colors.white,
        flexibleSpace: Container(
          decoration: const BoxDecoration(gradient: DPGradients.heroCard),
        ),
        leading: IconButton(
          icon: const Icon(
            Icons.arrow_back_ios_new_rounded,
            size: 18,
            color: Colors.white,
          ),
          onPressed: () => Navigator.of(context).pop(),
        ),
        titleSpacing: 0,
        title: Row(
          children: [
            _StationAvatar(imageUrl: widget.stationImage, size: 36),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    widget.stationName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: DPText.h4(color: Colors.white),
                  ),
                  Row(
                    children: [
                      Container(
                        width: 7,
                        height: 7,
                        decoration: const BoxDecoration(
                          color: Color(0xFF7CFFB0),
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 5),
                      Text(
                        'Active',
                        style: DPText.small(
                          color: Colors.white.withOpacity(0.85),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            onPressed: () {},
            icon: const Icon(Icons.call_outlined, size: 22, color: Colors.white),
          ),
          IconButton(
            onPressed: () {},
            icon: const Icon(Icons.more_vert_rounded, size: 22, color: Colors.white),
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
              // Fetch ALL messages without an orderBy filter, then sort
              // client-side. Using `.orderBy('created_at')` would silently
              // hide documents whose admin/server wrote a differently named
              // timestamp field (e.g. `createdAt`, `timestamp`, `sent_at`).
              stream: FirebaseFirestore.instance
                  .collection('chats')
                  .doc(widget.chatId)
                  .collection('messages')
                  .snapshots(),
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const Center(child: CircularProgressIndicator());
                }
                final allDocs = snapshot.data?.docs ?? [];
                // Sort newest-first using whichever timestamp field exists.
                final docs = [...allDocs];
                docs.sort((a, b) {
                  final aDt = _readMessageTime(a.data());
                  final bDt = _readMessageTime(b.data());
                  if (aDt == null && bDt == null) return 0;
                  if (aDt == null) return 1; // missing → bottom (oldest)
                  if (bDt == null) return -1;
                  return bDt.compareTo(aDt); // newest first (reverse list)
                });
                if (docs.isEmpty) {
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.all(28),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _StationAvatar(
                              imageUrl: widget.stationImage, size: 72),
                          const SizedBox(height: 12),
                          Text(
                            widget.stationName,
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                              color: Colors.black87,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            'Say hello to start the conversation',
                            style: TextStyle(
                              fontSize: 13,
                              color: Colors.black.withOpacity(0.5),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                }

                final hasPending = _pending.isNotEmpty;
                final firestoreMineLatestIndex = () {
                  for (int i = 0; i < docs.length; i++) {
                    final d = docs[i].data();
                    if (_readMessageSenderId(d) == myUid &&
                        _readMessageSenderRole(d) == widget.role) {
                      return i;
                    }
                  }
                  return -1;
                }();

                final totalCount = _pending.length + docs.length;

                return ListView.builder(
                  reverse: true,
                  controller: _scrollController,
                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 16),
                  itemCount: totalCount,
                  itemBuilder: (context, i) {
                    if (i < _pending.length) {
                      final pendingIdx = _pending.length - 1 - i;
                      final msg = _pending[pendingIdx];
                      final isLastPending = i == 0;
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _MessageBubble(
                            text: msg.text,
                            mine: true,
                            showAvatar: false,
                            stationImage: widget.stationImage,
                          ),
                          if (isLastPending)
                            _StatusLine(
                              status: msg.status,
                              onRetry: msg.status == 'failed'
                                  ? () => _retry(msg)
                                  : null,
                              onDiscard: msg.status == 'failed'
                                  ? () => _discard(msg)
                                  : null,
                            ),
                        ],
                      );
                    }

                    final docIdx = i - _pending.length;
                    final data = docs[docIdx].data();
                    final senderId = _readMessageSenderId(data);
                    final senderRole = _readMessageSenderRole(data);
                    final text = _readMessageText(data);
                    final dt = _readMessageTime(data);

                    final mine = _isMyMessage(
                      senderId: senderId,
                      senderRole: senderRole,
                      myUid: myUid,
                      myRole: widget.role,
                    );

                    final prevDt = (docIdx + 1 < docs.length)
                        ? _readMessageTime(docs[docIdx + 1].data())
                        : null;
                    final showTimestamp = dt != null &&
                        (prevDt == null ||
                            dt.difference(prevDt).inMinutes.abs() >= 10);

                    final showSent = !hasPending &&
                        mine &&
                        docIdx == firestoreMineLatestIndex;

                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (showTimestamp)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            child: Center(
                              child: Text(
                                _formatStamp(dt),
                                style: TextStyle(
                                  fontSize: 11,
                                  color: Colors.black.withOpacity(0.4),
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          ),
                        _MessageBubble(
                          text: text,
                          mine: mine,
                          showAvatar: !mine,
                          stationImage: widget.stationImage,
                        ),
                        if (showSent)
                          const _StatusLine(status: 'sent'),
                      ],
                    );
                  },
                );
              },
            ),
          ),
          _buildComposer(),
        ],
      ),
    );
  }

  /// Reads a message's timestamp using any of the common field-name
  /// variations the admin web/dashboard might use.
  DateTime? _readMessageTime(Map<String, dynamic> d) {
    final raw = d['created_at'] ??
        d['createdAt'] ??
        d['timestamp'] ??
        d['sent_at'] ??
        d['sentAt'] ??
        d['time'];
    if (raw is Timestamp) return raw.toDate();
    if (raw is DateTime) return raw;
    if (raw is String) return DateTime.tryParse(raw);
    if (raw is int) return DateTime.fromMillisecondsSinceEpoch(raw);
    return null;
  }

  String _readMessageText(Map<String, dynamic> d) {
    return (d['text'] ??
            d['message'] ??
            d['content'] ??
            d['body'] ??
            '')
        .toString();
  }

  String _readMessageSenderId(Map<String, dynamic> d) {
    return (d['sender_id'] ??
            d['senderId'] ??
            d['sender_uid'] ??
            d['senderUid'] ??
            d['user_id'] ??
            d['from'] ??
            '')
        .toString()
        .trim();
  }

  String _readMessageSenderRole(Map<String, dynamic> d) {
    return (d['sender_role'] ??
            d['senderRole'] ??
            d['role'] ??
            d['from_role'] ??
            d['fromRole'] ??
            '')
        .toString()
        .trim()
        .toLowerCase();
  }

  /// Decide whether a message belongs to the local user.
  /// Falls back to comparing only the sender id when role metadata is
  /// missing on legacy/admin messages.
  bool _isMyMessage({
    required String senderId,
    required String senderRole,
    required String myUid,
    required String myRole,
  }) {
    if (senderId.isEmpty) return false;
    if (senderId == myUid) {
      // If there's no role recorded, trust the uid match.
      if (senderRole.isEmpty) return true;
      return senderRole == myRole;
    }
    return false;
  }

  String _formatStamp(DateTime dt) {
    final now = DateTime.now();
    final h = dt.hour % 12 == 0 ? 12 : dt.hour % 12;
    final m = dt.minute.toString().padLeft(2, '0');
    final period = dt.hour >= 12 ? 'PM' : 'AM';
    final time = '$h:$m $period';
    if (dt.year == now.year && dt.month == now.month && dt.day == now.day) {
      return time;
    }
    final daysAgo = now.difference(dt).inDays;
    if (daysAgo < 7) {
      const wd = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
      return '${wd[dt.weekday - 1]} $time';
    }
    return '${dt.month}/${dt.day}/${dt.year} $time';
  }

  Widget _buildComposer() {
    return Container(
      padding: EdgeInsets.fromLTRB(
          12, 8, 12, MediaQuery.of(context).padding.bottom + 8),
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border(top: BorderSide(color: DPColors.borderSoft)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.04),
            blurRadius: 12,
            offset: const Offset(0, -4),
          ),
        ],
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: _kBrandBlue.withOpacity(0.18),
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Icon(Icons.add_rounded, color: _kBrandDark, size: 22),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Container(
              constraints: const BoxConstraints(minHeight: 40, maxHeight: 120),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
              decoration: BoxDecoration(
                color: const Color(0xFFF1F4F8),
                borderRadius: BorderRadius.circular(20),
              ),
              child: TextField(
                controller: _input,
                minLines: 1,
                maxLines: 5,
                textCapitalization: TextCapitalization.sentences,
                onSubmitted: (_) => _send(),
                decoration: const InputDecoration(
                  hintText: 'Type a message…',
                  hintStyle: TextStyle(color: Colors.black38, fontSize: 14),
                  border: InputBorder.none,
                  isDense: true,
                  contentPadding: EdgeInsets.symmetric(vertical: 10),
                ),
                style: const TextStyle(fontSize: 14),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Container(
            width: 44,
            height: 44,
            decoration: const BoxDecoration(
              gradient: DPGradients.heroCard,
              shape: BoxShape.circle,
              boxShadow: [
                BoxShadow(
                  color: Color(0x330C2F56),
                  blurRadius: 12,
                  offset: Offset(0, 4),
                ),
              ],
            ),
            child: Material(
              color: Colors.transparent,
              shape: const CircleBorder(),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: _send,
                child: const Center(
                  child: Icon(
                    Icons.send_rounded,
                    color: Colors.white,
                    size: 20,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MessageBubble extends StatelessWidget {
  const _MessageBubble({
    required this.text,
    required this.mine,
    required this.showAvatar,
    required this.stationImage,
  });

  final String text;
  final bool mine;
  final bool showAvatar;
  final String stationImage;

  @override
  Widget build(BuildContext context) {
    final textColor = mine ? Colors.white : DPColors.text;
    final radius = mine
        ? const BorderRadius.only(
            topLeft: Radius.circular(18),
            topRight: Radius.circular(18),
            bottomLeft: Radius.circular(18),
            bottomRight: Radius.circular(4),
          )
        : const BorderRadius.only(
            topLeft: Radius.circular(18),
            topRight: Radius.circular(18),
            bottomLeft: Radius.circular(4),
            bottomRight: Radius.circular(18),
          );

    final bubble = Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        gradient: mine ? DPGradients.heroCard : null,
        color: mine ? null : Colors.white,
        borderRadius: radius,
        boxShadow: mine ? null : DPShadows.sm,
      ),
      child: Text(
        text,
        style: DPText.body(color: textColor),
      ),
    );

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        mainAxisAlignment:
            mine ? MainAxisAlignment.end : MainAxisAlignment.start,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (!mine) ...[
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: showAvatar
                  ? _StationAvatar(imageUrl: stationImage, size: 28)
                  : const SizedBox(width: 28, height: 28),
            ),
          ],
          Flexible(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: MediaQuery.of(context).size.width * 0.72,
              ),
              child: bubble,
            ),
          ),
          if (mine) const SizedBox(width: 6),
        ],
      ),
    );
  }
}

class _StatusLine extends StatelessWidget {
  const _StatusLine({
    required this.status,
    this.onRetry,
    this.onDiscard,
  });

  /// 'sending' | 'sent' | 'failed'
  final String status;
  final VoidCallback? onRetry;
  final VoidCallback? onDiscard;

  @override
  Widget build(BuildContext context) {
    String label;
    Color color;
    IconData? icon;
    switch (status) {
      case 'sending':
        label = 'Sending…';
        color = Colors.black.withOpacity(0.45);
        icon = Icons.access_time_rounded;
        break;
      case 'failed':
        label = 'Failed to send';
        color = const Color(0xFFD32F2F);
        icon = Icons.error_outline_rounded;
        break;
      case 'sent':
      default:
        label = 'Sent';
        color = Colors.black.withOpacity(0.45);
        icon = Icons.check_circle_outline_rounded;
        break;
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 2, 10, 6),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          Icon(icon, size: 11, color: color),
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(
              fontSize: 10.5,
              color: color,
              fontWeight: FontWeight.w600,
            ),
          ),
          if (status == 'failed' && onRetry != null) ...[
            const SizedBox(width: 8),
            GestureDetector(
              onTap: onRetry,
              child: const Text(
                'Retry',
                style: TextStyle(
                  fontSize: 10.5,
                  color: Color(0xFF0C2F56),
                  fontWeight: FontWeight.w800,
                  decoration: TextDecoration.underline,
                ),
              ),
            ),
          ],
          if (status == 'failed' && onDiscard != null) ...[
            const SizedBox(width: 8),
            GestureDetector(
              onTap: onDiscard,
              child: Text(
                'Discard',
                style: TextStyle(
                  fontSize: 10.5,
                  color: Colors.black.withOpacity(0.55),
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
