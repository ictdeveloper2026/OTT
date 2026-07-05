import 'package:flutter/material.dart';

import '../../../core/di/injection.dart';
import '../../../core/network/api_service.dart';
import '../../../core/theme/app_theme.dart';
import 'plan_edit_screen.dart';

// Formats a number as an Indian-style ₹ amount with thousands separators.
String _money(num? v) {
  final n = (v ?? 0).round();
  final s = n.abs().toString();
  final buf = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) buf.write(',');
    buf.write(s[i]);
  }
  return '${n < 0 ? '-' : ''}₹$buf';
}

// ── Admin Users Screen ─────────────────────────────────────────────────────────
class AdminUsersScreen extends StatefulWidget {
  const AdminUsersScreen({super.key});
  @override
  State<AdminUsersScreen> createState() => _AdminUsersScreenState();
}

class _AdminUsersScreenState extends State<AdminUsersScreen> {
  final _api = sl<ApiService>();
  final _searchController = TextEditingController();
  List<Map<String, dynamic>> _users = [];
  Map<String, dynamic> _stats = {};
  String _role = 'all';
  int _page = 1;
  bool _hasMore = false;
  bool _loading = true;
  bool _loadingMore = false;
  String? _error;

  String? get _search => _searchController.text.trim().isEmpty ? null : _searchController.text.trim();

  @override
  void initState() {
    super.initState();
    _load();
  }

  // Loads page 1 (replaces the list). Also refreshes header stats.
  Future<void> _load() async {
    setState(() { _loading = true; _error = null; _page = 1; });
    try {
      final results = await Future.wait([
        _api.adminGetUsers(page: 1, search: _search, role: _role),
        _api.getAdminStats(),
      ]);
      if (!mounted) return;
      final paged = results[0];
      setState(() {
        _users = ((paged['data'] ?? const []) as List).map((e) => Map<String, dynamic>.from(e)).toList();
        _hasMore = paged['hasNextPage'] == true;
        _stats = results[1];
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() { _error = '$e'; _loading = false; });
    }
  }

  Future<void> _loadMore() async {
    if (_loadingMore || !_hasMore) return;
    setState(() => _loadingMore = true);
    try {
      final paged = await _api.adminGetUsers(page: _page + 1, search: _search, role: _role);
      if (!mounted) return;
      setState(() {
        _page += 1;
        _users.addAll(((paged['data'] ?? const []) as List).map((e) => Map<String, dynamic>.from(e)));
        _hasMore = paged['hasNextPage'] == true;
        _loadingMore = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loadingMore = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error: $e')));
    }
  }

  Future<void> _setStatus(Map<String, dynamic> user, String status) async {
    try {
      await _api.adminChangeUserStatus(user['id'].toString(), status);
      await _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error: $e')));
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<OttColors>()!;
    return Column(children: [
      Container(
        padding: const EdgeInsets.all(16),
        color: colors.surface,
        child: Row(children: [
          Text('Users', style: TextStyle(color: colors.textPrimary, fontSize: 20, fontWeight: FontWeight.bold)),
          const Spacer(),
          _statChip('Total', '${_stats['totalUsers'] ?? '—'}', colors),
          const SizedBox(width: 8),
          _statChip('Subscribers', '${_stats['activeSubscriptions'] ?? '—'}', colors, color: colors.primary),
        ]),
      ),
      Padding(
        padding: const EdgeInsets.all(16),
        child: Row(children: [
          Expanded(
            child: TextField(
              controller: _searchController,
              style: TextStyle(color: colors.textPrimary),
              decoration: InputDecoration(
                hintText: 'Search by name or email…',
                hintStyle: TextStyle(color: colors.textSecondary),
                prefixIcon: Icon(Icons.search, color: colors.textSecondary),
                filled: true,
                fillColor: colors.surface,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide.none),
              ),
              onSubmitted: (_) => _load(),
            ),
          ),
          const SizedBox(width: 12),
          DropdownButton<String>(
            value: _role,
            dropdownColor: colors.surface,
            style: TextStyle(color: colors.textPrimary),
            underline: const SizedBox.shrink(),
            items: const [
              DropdownMenuItem(value: 'all', child: Text('All')),
              DropdownMenuItem(value: 'viewer', child: Text('Viewers')),
              DropdownMenuItem(value: 'creator', child: Text('Creators')),
              DropdownMenuItem(value: 'admin', child: Text('Admins')),
            ],
            onChanged: (v) { setState(() => _role = v ?? 'all'); _load(); },
          ),
        ]),
      ),
      Expanded(
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : _error != null
                ? _ErrorView(message: _error!, onRetry: _load)
                : _users.isEmpty
                    ? Center(child: Text('No users found', style: TextStyle(color: colors.textSecondary)))
                    : ListView.separated(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        itemCount: _users.length + (_hasMore ? 1 : 0),
                        separatorBuilder: (_, __) => Divider(color: colors.divider, height: 1),
                        itemBuilder: (_, i) {
                          if (i >= _users.length) {
                            return Padding(
                              padding: const EdgeInsets.all(12),
                              child: Center(
                                child: _loadingMore
                                    ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                                    : TextButton(onPressed: _loadMore, child: const Text('Load more')),
                              ),
                            );
                          }
                          return _userTile(colors, _users[i]);
                        },
                      ),
      ),
    ]);
  }

  Widget _statChip(String label, String value, OttColors colors, {Color? color}) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(color: (color ?? colors.textSecondary).withOpacity(0.1), borderRadius: BorderRadius.circular(8)),
        child: Column(children: [
          Text(value, style: TextStyle(color: color ?? colors.textSecondary, fontWeight: FontWeight.bold, fontSize: 14)),
          Text(label, style: TextStyle(color: colors.textSecondary, fontSize: 10)),
        ]),
      );

  Widget _userTile(OttColors colors, Map<String, dynamic> u) {
    final name = [u['firstName'], u['lastName']].where((e) => e != null && '$e'.isNotEmpty).join(' ');
    final blocked = u['isBlocked'] == true;
    final role = (u['role'] ?? 'viewer').toString();
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(vertical: 4),
      leading: CircleAvatar(
        backgroundColor: blocked ? colors.textSecondary : colors.primary,
        child: Text((name.isNotEmpty ? name[0] : (u['email'] ?? '?').toString()[0]).toUpperCase(), style: const TextStyle(color: Colors.white, fontSize: 14)),
      ),
      title: Text(name.isEmpty ? (u['email'] ?? '').toString() : name, style: TextStyle(color: colors.textPrimary, fontWeight: FontWeight.w500)),
      subtitle: Text('${u['email'] ?? ''} · $role', style: TextStyle(color: colors.textSecondary, fontSize: 12)),
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(color: (blocked ? Colors.red : Colors.green).withOpacity(0.15), borderRadius: BorderRadius.circular(12)),
          child: Text(blocked ? 'Blocked' : 'Active', style: TextStyle(color: blocked ? Colors.red : Colors.green, fontSize: 11)),
        ),
        PopupMenuButton<String>(
          color: colors.surface,
          icon: Icon(Icons.more_vert, color: colors.textSecondary),
          onSelected: (a) => _setStatus(u, a == 'block' ? 'blocked' : 'active'),
          itemBuilder: (_) => [
            if (!blocked) PopupMenuItem(value: 'block', child: Text('Block user', style: TextStyle(color: Colors.orange)))
            else PopupMenuItem(value: 'unblock', child: Text('Unblock user', style: TextStyle(color: Colors.green))),
          ],
        ),
      ]),
    );
  }
}

// ── Admin Analytics Screen ─────────────────────────────────────────────────────
class AdminAnalyticsScreen extends StatefulWidget {
  const AdminAnalyticsScreen({super.key});
  @override
  State<AdminAnalyticsScreen> createState() => _AdminAnalyticsScreenState();
}

class _AdminAnalyticsScreenState extends State<AdminAnalyticsScreen> {
  final _api = sl<ApiService>();
  Map<String, dynamic> _stats = {};
  List<Map<String, dynamic>> _revenue = [];
  List<Map<String, dynamic>> _topContent = [];
  List<Map<String, dynamic>> _regions = [];
  List<Map<String, dynamic>> _genres = [];
  List<Map<String, dynamic>> _devices = [];
  Map<String, dynamic> _timeOfDay = {};
  Map<String, dynamic> _qoe = {};
  bool _loading = true;
  String? _error;
  String _period = '30d';

  // Period options offered by the selector; every value is accepted by the period-scoped endpoints.
  static const _periods = {'7d': '7 days', '30d': '30 days', '90d': '90 days', '365d': '1 year'};

  static List<Map<String, dynamic>> _mapList(dynamic v) =>
      (v as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _changePeriod(String period) {
    if (period == _period) return;
    setState(() => _period = period);
    _load();
  }

  Future<void> _load() async {
    setState(() { _loading = true; _error = null; });
    try {
      final results = await Future.wait([
        _api.getAdminStats(),
        _api.getAdminAnalytics(period: _period),
        _api.adminGetTopContent(limit: 10),
        _api.adminGetRegions(),
        _api.adminGetGenreConsumption(period: _period),
        _api.adminGetDeviceBreakdown(period: _period),
        _api.adminGetTimeOfDay(period: _period),
        _api.adminGetQoe(period: _period),
      ]);
      if (!mounted) return;
      setState(() {
        _stats = results[0] as Map<String, dynamic>;
        _revenue = _mapList(results[1]);
        _topContent = _mapList(results[2]);
        _regions = _mapList(results[3]);
        _genres = _mapList(results[4]);
        _devices = _mapList(results[5]);
        _timeOfDay = results[6] as Map<String, dynamic>;
        _qoe = results[7] as Map<String, dynamic>;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() { _error = '$e'; _loading = false; });
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<OttColors>()!;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _periodSelector(colors),
      Expanded(
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : _error != null
                ? _ErrorView(message: _error!, onRetry: _load)
                : _content(colors),
      ),
    ]);
  }

  // Segmented time-range control; keeps its place while data reloads underneath.
  Widget _periodSelector(OttColors colors) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
        child: Row(children: [
          for (final entry in _periods.entries)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(
                label: Text(entry.value),
                selected: _period == entry.key,
                onSelected: _loading ? null : (_) => _changePeriod(entry.key),
                showCheckmark: false,
                selectedColor: colors.primary,
                backgroundColor: colors.surface,
                labelStyle: TextStyle(
                  color: _period == entry.key ? Colors.white : colors.textSecondary,
                  fontSize: 12,
                  fontWeight: _period == entry.key ? FontWeight.w600 : FontWeight.normal,
                ),
                side: BorderSide(color: _period == entry.key ? colors.primary : colors.textSecondary.withOpacity(0.3)),
              ),
            ),
        ]),
      );

  Widget _content(OttColors colors) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        GridView.count(
          crossAxisCount: 2, shrinkWrap: true, physics: const NeverScrollableScrollPhysics(),
          crossAxisSpacing: 12, mainAxisSpacing: 12, childAspectRatio: 1.7,
          children: [
            _metric('Total Users', '${_stats['totalUsers'] ?? 0}', Icons.people_outline, Colors.blue, colors),
            _metric('Active Subs', '${_stats['activeSubscriptions'] ?? 0}', Icons.card_membership, Colors.green, colors),
            _metric('Content', '${_stats['totalContent'] ?? 0}', Icons.movie_outlined, Colors.orange, colors),
            _metric('Live Now', '${_stats['liveStreams'] ?? 0}', Icons.live_tv, colors.primary, colors),
          ],
        ),
        const SizedBox(height: 20),
        Text('Revenue (last ${_periods[_period]})', style: TextStyle(color: colors.textPrimary, fontWeight: FontWeight.bold, fontSize: 16)),
        const SizedBox(height: 4),
        Text('This month so far: ${_money(_stats['monthlyRevenue'])}', style: TextStyle(color: colors.textSecondary, fontSize: 12)),
        const SizedBox(height: 12),
        _RevenueBars(data: _revenue),
        const SizedBox(height: 20),
        Text('Top content by views', style: TextStyle(color: colors.textPrimary, fontWeight: FontWeight.bold, fontSize: 16)),
        Text('Tap a title to see where viewers pause & skip', style: TextStyle(color: colors.textSecondary, fontSize: 11)),
        const SizedBox(height: 8),
        if (_topContent.isEmpty)
          Text('No view data yet', style: TextStyle(color: colors.textSecondary, fontSize: 12))
        else
          ..._topContent.asMap().entries.map((e) => InkWell(
                onTap: () => _showEngagement(e.value),
                borderRadius: BorderRadius.circular(8),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(children: [
                    SizedBox(width: 24, child: Text('#${e.key + 1}', style: TextStyle(color: colors.primary, fontWeight: FontWeight.bold))),
                    Expanded(child: Text((e.value['title'] ?? '').toString(), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: colors.textPrimary))),
                    Text('${e.value['views'] ?? 0} views', style: TextStyle(color: colors.textSecondary, fontSize: 12)),
                    Icon(Icons.chevron_right, color: colors.textSecondary, size: 18),
                  ]),
                ),
              )),
        const SizedBox(height: 20),
        Text('Top regions', style: TextStyle(color: colors.textPrimary, fontWeight: FontWeight.bold, fontSize: 16)),
        const SizedBox(height: 8),
        if (_regions.isEmpty)
          Text('No regional data yet', style: TextStyle(color: colors.textSecondary, fontSize: 12))
        else
          ..._regions.map((r) {
            final total = _regions.fold<num>(0, (s, x) => s + ((x['count'] ?? 0) as num));
            final pct = total == 0 ? 0.0 : ((r['count'] ?? 0) as num) / total;
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Expanded(child: Text((r['country'] ?? 'Unknown').toString(), style: TextStyle(color: colors.textPrimary, fontSize: 13))),
                  Text('${((pct) * 100).round()}%', style: TextStyle(color: colors.textSecondary, fontSize: 12)),
                ]),
                const SizedBox(height: 4),
                LinearProgressIndicator(value: pct.toDouble(), backgroundColor: colors.background, color: colors.primary, minHeight: 4, borderRadius: BorderRadius.circular(2)),
              ]),
            );
          }),

        // ── What genres they binge ──
        const SizedBox(height: 24),
        Text('What genres they binge', style: TextStyle(color: colors.textPrimary, fontWeight: FontWeight.bold, fontSize: 16)),
        Text('Watch-time share by genre (last ${_periods[_period]})', style: TextStyle(color: colors.textSecondary, fontSize: 11)),
        const SizedBox(height: 8),
        if (_genres.isEmpty)
          Text('No watch-time data yet', style: TextStyle(color: colors.textSecondary, fontSize: 12))
        else
          ..._genres.take(8).map((g) {
            final share = ((g['sharePercent'] ?? 0) as num).toDouble();
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Expanded(child: Text((g['genre'] ?? 'Unknown').toString(), style: TextStyle(color: colors.textPrimary, fontSize: 13))),
                  Text('${(g['watchHours'] ?? 0)} h · ${share.round()}%', style: TextStyle(color: colors.textSecondary, fontSize: 12)),
                ]),
                const SizedBox(height: 4),
                LinearProgressIndicator(value: (share / 100).clamp(0.0, 1.0), backgroundColor: colors.background, color: Colors.deepPurpleAccent, minHeight: 4, borderRadius: BorderRadius.circular(2)),
              ]),
            );
          }),

        // ── When viewers watch ──
        const SizedBox(height: 24),
        Text('When viewers watch', style: TextStyle(color: colors.textPrimary, fontWeight: FontWeight.bold, fontSize: 16)),
        const SizedBox(height: 12),
        _HourHistogram(byHour: _mapList(_timeOfDay['byHour'] ?? const []), colors: colors),
        const SizedBox(height: 16),
        _WeekdayBars(byDayOfWeek: _mapList(_timeOfDay['byDayOfWeek'] ?? const []), colors: colors),

        // ── Devices & platforms ──
        const SizedBox(height: 24),
        Text('Devices & platforms', style: TextStyle(color: colors.textPrimary, fontWeight: FontWeight.bold, fontSize: 16)),
        const SizedBox(height: 8),
        if (_devices.isEmpty)
          Text('No device data yet', style: TextStyle(color: colors.textSecondary, fontSize: 12))
        else
          ...(() {
            final total = _devices.fold<num>(0, (s, x) => s + ((x['count'] ?? 0) as num));
            return _devices.take(8).map((d) {
              final count = (d['count'] ?? 0) as num;
              final pct = total == 0 ? 0.0 : count / total;
              final label = '${d['deviceType'] ?? 'unknown'} · ${d['platform'] ?? 'unknown'}';
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 5),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Expanded(child: Text(label, style: TextStyle(color: colors.textPrimary, fontSize: 13))),
                    Text('${(pct * 100).round()}%', style: TextStyle(color: colors.textSecondary, fontSize: 12)),
                  ]),
                  const SizedBox(height: 4),
                  LinearProgressIndicator(value: pct.toDouble(), backgroundColor: colors.background, color: Colors.tealAccent.shade700, minHeight: 4, borderRadius: BorderRadius.circular(2)),
                ]),
              );
            });
          })(),

        // ── Playback quality (QoE) ──
        const SizedBox(height: 24),
        Text('Playback quality (QoE)', style: TextStyle(color: colors.textPrimary, fontWeight: FontWeight.bold, fontSize: 16)),
        Text('Startup, rebuffering & errors — the strongest churn signal', style: TextStyle(color: colors.textSecondary, fontSize: 11)),
        const SizedBox(height: 10),
        ...(() {
          final s = Map<String, dynamic>.from(_qoe['summary'] ?? const {});
          num q(String k) => (s[k] ?? 0) as num;
          if (s.isEmpty || (q('startupSamples') == 0 && q('rebufferCount') == 0 && q('errorCount') == 0)) {
            return [Text('No playback-quality data yet', style: TextStyle(color: colors.textSecondary, fontSize: 12))];
          }
          final byPlatform = _mapList(_qoe['byPlatform'] ?? const []);
          return <Widget>[
            Row(children: [
              Expanded(child: _qoeTile(colors, 'Avg startup', '${(q('avgStartupMs') / 1000).toStringAsFixed(1)}s', Icons.hourglass_top, Colors.blueAccent)),
              const SizedBox(width: 10),
              Expanded(child: _qoeTile(colors, 'Rebuffers/hr', q('rebuffersPerHour').toStringAsFixed(2), Icons.sync_problem, Colors.orangeAccent)),
              const SizedBox(width: 10),
              Expanded(child: _qoeTile(colors, 'Errors', '${q('errorCount')}', Icons.error_outline, Colors.redAccent)),
            ]),
            const SizedBox(height: 8),
            Text('${q('slowStartups')} slow starts (>4s) · avg stall ${(q('avgStallMs') / 1000).toStringAsFixed(1)}s · ${q('watchHours')}h watched',
                style: TextStyle(color: colors.textSecondary, fontSize: 11)),
            if (byPlatform.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text('By platform', style: TextStyle(color: colors.textPrimary, fontWeight: FontWeight.w600, fontSize: 13)),
              const SizedBox(height: 4),
              ...byPlatform.map((p) => Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(children: [
                      Expanded(child: Text((p['platform'] ?? 'unknown').toString(), style: TextStyle(color: colors.textPrimary, fontSize: 13))),
                      Text('${((p['avgStartupMs'] ?? 0) as num) / 1000 == 0 ? '—' : '${(((p['avgStartupMs'] ?? 0) as num) / 1000).toStringAsFixed(1)}s'} start · ${p['rebufferCount'] ?? 0} rebuf · ${p['errorCount'] ?? 0} err',
                          style: TextStyle(color: colors.textSecondary, fontSize: 12)),
                    ]),
                  )),
            ],
          ];
        })(),

        const SizedBox(height: 24),
      ]),
    );
  }

  Widget _qoeTile(OttColors colors, String label, String value, IconData icon, Color color) => Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(color: colors.surface, borderRadius: BorderRadius.circular(12)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, color: color, size: 20),
          const SizedBox(height: 8),
          Text(value, style: TextStyle(color: colors.textPrimary, fontSize: 18, fontWeight: FontWeight.bold)),
          Text(label, style: TextStyle(color: colors.textSecondary, fontSize: 11)),
        ]),
      );

  // Loads and shows pause/skip hotspots for a single title in a bottom sheet.
  void _showEngagement(Map<String, dynamic> content) {
    final id = (content['id'] ?? '').toString();
    if (id.isEmpty) return;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _EngagementSheet(
        api: _api,
        contentId: id,
        title: (content['title'] ?? 'Title').toString(),
      ),
    );
  }

  Widget _metric(String label, String value, IconData icon, Color color, OttColors colors) => Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(color: colors.surface, borderRadius: BorderRadius.circular(12)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(icon, color: color, size: 20),
          const Spacer(),
          Text(value, style: TextStyle(color: colors.textPrimary, fontSize: 20, fontWeight: FontWeight.bold)),
          Text(label, style: TextStyle(color: colors.textSecondary, fontSize: 11)),
        ]),
      );
}

// 24-bar hour-of-day histogram (0–23) with a peak-hour callout.
class _HourHistogram extends StatelessWidget {
  final List<Map<String, dynamic>> byHour;
  final OttColors colors;
  const _HourHistogram({required this.byHour, required this.colors});

  @override
  Widget build(BuildContext context) {
    final counts = List<int>.filled(24, 0);
    for (final e in byHour) {
      final h = ((e['hour'] ?? 0) as num).toInt();
      if (h >= 0 && h < 24) counts[h] = ((e['count'] ?? 0) as num).toInt();
    }
    final maxCount = counts.fold<int>(0, (m, c) => c > m ? c : m);
    if (maxCount == 0) {
      return Text('No viewing activity yet', style: TextStyle(color: colors.textSecondary, fontSize: 12));
    }
    final peak = counts.indexOf(maxCount);

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Peak: ${_hourLabel(peak)}', style: TextStyle(color: colors.textSecondary, fontSize: 11)),
      const SizedBox(height: 6),
      SizedBox(
        height: 90,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            for (var h = 0; h < 24; h++)
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 1),
                  child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
                    Container(
                      height: (counts[h] / maxCount * 78).clamp(2.0, 78.0),
                      decoration: BoxDecoration(
                        color: h == peak ? colors.primary : colors.primary.withOpacity(0.4),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ]),
                ),
              ),
          ],
        ),
      ),
      const SizedBox(height: 4),
      Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
        for (final l in ['12a', '6a', '12p', '6p', '11p'])
          Text(l, style: TextStyle(color: colors.textSecondary, fontSize: 10)),
      ]),
    ]);
  }

  String _hourLabel(int h) {
    final period = h < 12 ? 'am' : 'pm';
    final display = h % 12 == 0 ? 12 : h % 12;
    return '$display$period';
  }
}

// Sun–Sat horizontal activity bars.
class _WeekdayBars extends StatelessWidget {
  final List<Map<String, dynamic>> byDayOfWeek;
  final OttColors colors;
  const _WeekdayBars({required this.byDayOfWeek, required this.colors});

  static const _labels = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];

  @override
  Widget build(BuildContext context) {
    final counts = List<int>.filled(7, 0);
    for (final e in byDayOfWeek) {
      final d = ((e['dayOfWeek'] ?? 0) as num).toInt();
      if (d >= 0 && d < 7) counts[d] = ((e['count'] ?? 0) as num).toInt();
    }
    final maxCount = counts.fold<int>(0, (m, c) => c > m ? c : m);
    if (maxCount == 0) return const SizedBox.shrink();

    return Column(children: [
      for (var d = 0; d < 7; d++)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(children: [
            SizedBox(width: 34, child: Text(_labels[d], style: TextStyle(color: colors.textSecondary, fontSize: 12))),
            Expanded(
              child: LinearProgressIndicator(
                value: counts[d] / maxCount,
                backgroundColor: colors.background,
                color: colors.primary.withOpacity(0.7),
                minHeight: 8,
                borderRadius: BorderRadius.circular(4),
              ),
            ),
          ]),
        ),
    ]);
  }
}

// Bottom sheet: pause/skip hotspots along a single title's timeline.
class _EngagementSheet extends StatefulWidget {
  final ApiService api;
  final String contentId;
  final String title;
  const _EngagementSheet({required this.api, required this.contentId, required this.title});

  @override
  State<_EngagementSheet> createState() => _EngagementSheetState();
}

class _EngagementSheetState extends State<_EngagementSheet> {
  List<Map<String, dynamic>> _hotspots = [];
  int _bucketSeconds = 30;
  int _sampled = 0;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final res = await widget.api.adminGetEngagement(widget.contentId);
      if (!mounted) return;
      setState(() {
        _bucketSeconds = ((res['bucketSeconds'] ?? 30) as num).toInt();
        _sampled = ((res['sampled'] ?? 0) as num).toInt();
        _hotspots = (res['hotspots'] as List? ?? const [])
            .map((e) => Map<String, dynamic>.from(e as Map)).toList();
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() { _error = '$e'; _loading = false; });
    }
  }

  String _mmss(int seconds) {
    final m = (seconds ~/ 60).toString();
    final s = (seconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<OttColors>()!;
    final maxVal = _hotspots.fold<int>(1, (m, h) {
      final v = (((h['pauses'] ?? 0) as num) + ((h['skips'] ?? 0) as num)).toInt();
      return v > m ? v : m;
    });

    return DraggableScrollableSheet(
      initialChildSize: 0.7,
      minChildSize: 0.4,
      maxChildSize: 0.95,
      expand: false,
      builder: (context, scrollController) => Container(
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        ),
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Center(child: Container(width: 40, height: 4, decoration: BoxDecoration(color: colors.textSecondary.withOpacity(0.4), borderRadius: BorderRadius.circular(2)))),
          const SizedBox(height: 12),
          Text('Engagement hotspots', style: TextStyle(color: colors.textPrimary, fontWeight: FontWeight.bold, fontSize: 16)),
          Text(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: colors.textSecondary, fontSize: 13)),
          const SizedBox(height: 4),
          Row(children: [
            _legendDot(Colors.orangeAccent, 'Pause', colors),
            const SizedBox(width: 16),
            _legendDot(Colors.redAccent, 'Skip', colors),
          ]),
          const SizedBox(height: 12),
          Expanded(
            child: Builder(builder: (_) {
              if (_loading) return const Center(child: CircularProgressIndicator());
              if (_error != null) return Center(child: Text(_error!, style: TextStyle(color: colors.textSecondary)));
              if (_hotspots.isEmpty) {
                return Center(child: Text('No pause/skip events captured yet', style: TextStyle(color: colors.textSecondary, fontSize: 13)));
              }
              return ListView.builder(
                controller: scrollController,
                itemCount: _hotspots.length,
                itemBuilder: (_, i) {
                  final h = _hotspots[i];
                  final pos = ((h['positionSeconds'] ?? 0) as num).toInt();
                  final pauses = ((h['pauses'] ?? 0) as num).toInt();
                  final skips = ((h['skips'] ?? 0) as num).toInt();
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 5),
                    child: Row(children: [
                      SizedBox(width: 74, child: Text('${_mmss(pos)}–${_mmss(pos + _bucketSeconds)}', style: TextStyle(color: colors.textSecondary, fontSize: 11))),
                      Expanded(
                        child: Row(children: [
                          if (pauses > 0)
                            Flexible(flex: pauses, child: Container(height: 14, decoration: BoxDecoration(color: Colors.orangeAccent, borderRadius: BorderRadius.circular(2)))),
                          if (skips > 0)
                            Flexible(flex: skips, child: Container(height: 14, margin: EdgeInsets.only(left: pauses > 0 ? 2 : 0), decoration: BoxDecoration(color: Colors.redAccent, borderRadius: BorderRadius.circular(2)))),
                          Flexible(flex: (maxVal - pauses - skips).clamp(0, maxVal), child: const SizedBox()),
                        ]),
                      ),
                      const SizedBox(width: 8),
                      SizedBox(width: 28, child: Text('${pauses + skips}', textAlign: TextAlign.right, style: TextStyle(color: colors.textPrimary, fontSize: 12))),
                    ]),
                  );
                },
              );
            }),
          ),
          if (!_loading && _error == null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text('Based on $_sampled recent events · ${_bucketSeconds}s buckets', style: TextStyle(color: colors.textSecondary, fontSize: 11)),
            ),
        ]),
      ),
    );
  }

  Widget _legendDot(Color color, String label, OttColors colors) => Row(mainAxisSize: MainAxisSize.min, children: [
        Container(width: 10, height: 10, decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(2))),
        const SizedBox(width: 5),
        Text(label, style: TextStyle(color: colors.textSecondary, fontSize: 12)),
      ]);
}

// ── Admin Revenue Screen ───────────────────────────────────────────────────────
class AdminRevenueScreen extends StatefulWidget {
  const AdminRevenueScreen({super.key});
  @override
  State<AdminRevenueScreen> createState() => _AdminRevenueScreenState();
}

class _AdminRevenueScreenState extends State<AdminRevenueScreen> {
  final _api = sl<ApiService>();
  Map<String, dynamic> _stats = {};
  List<Map<String, dynamic>> _revenue = [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() { _loading = true; _error = null; });
    try {
      final results = await Future.wait([_api.getAdminStats(), _api.getAdminAnalytics(period: '90d')]);
      if (!mounted) return;
      setState(() {
        _stats = results[0] as Map<String, dynamic>;
        _revenue = (results[1] as List).map((e) => Map<String, dynamic>.from(e)).toList();
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() { _error = '$e'; _loading = false; });
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<OttColors>()!;
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) return _ErrorView(message: _error!, onRetry: _load);
    final total90 = _revenue.fold<num>(0, (s, r) => s + (r['amount'] ?? 0));
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        GridView.count(
          crossAxisCount: 2, shrinkWrap: true, physics: const NeverScrollableScrollPhysics(),
          crossAxisSpacing: 12, mainAxisSpacing: 12, childAspectRatio: 1.6,
          children: [
            _card('This Month', _money(_stats['monthlyRevenue']), colors.primary, colors),
            _card('Last 90 Days', _money(total90), Colors.green, colors),
            _card('Active Subs', '${_stats['activeSubscriptions'] ?? 0}', Colors.blue, colors),
            _card('Content', '${_stats['totalContent'] ?? 0}', Colors.orange, colors),
          ],
        ),
        const SizedBox(height: 20),
        Text('Daily revenue (last 90 days)', style: TextStyle(color: colors.textPrimary, fontWeight: FontWeight.bold, fontSize: 16)),
        const SizedBox(height: 12),
        _RevenueBars(data: _revenue),
        const SizedBox(height: 12),
        if (_revenue.isEmpty)
          Text('No successful payments in this period yet.', style: TextStyle(color: colors.textSecondary, fontSize: 12)),
      ]),
    );
  }

  Widget _card(String label, String value, Color color, OttColors colors) => Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(color: colors.surface, borderRadius: BorderRadius.circular(12)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          Text(label, style: TextStyle(color: colors.textSecondary, fontSize: 12)),
          Text(value, style: TextStyle(color: color, fontSize: 18, fontWeight: FontWeight.bold)),
        ]),
      );
}

// Simple bar chart from [{label, amount}] with no external chart dependency.
class _RevenueBars extends StatelessWidget {
  final List<Map<String, dynamic>> data;
  const _RevenueBars({required this.data});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<OttColors>()!;
    if (data.isEmpty) {
      return Container(
        height: 140,
        decoration: BoxDecoration(color: colors.surface, borderRadius: BorderRadius.circular(12)),
        alignment: Alignment.center,
        child: Text('No revenue data', style: TextStyle(color: colors.textSecondary)),
      );
    }
    final maxAmount = data.map((r) => (r['amount'] ?? 0) as num).fold<num>(1, (a, b) => a > b ? a : b);
    return Container(
      height: 160,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: colors.surface, borderRadius: BorderRadius.circular(12)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: data.map((r) {
          final amount = (r['amount'] ?? 0) as num;
          final h = (amount / maxAmount * 120).clamp(2.0, 120.0);
          return Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 1.5),
              child: Tooltip(
                message: '${r['label']}: ${_money(amount)}',
                child: Container(height: h.toDouble(), decoration: BoxDecoration(
                  color: colors.primary, borderRadius: const BorderRadius.vertical(top: Radius.circular(3)),
                )),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }
}

// ── Admin Plans Screen ─────────────────────────────────────────────────────────
class AdminPlansScreen extends StatefulWidget {
  const AdminPlansScreen({super.key});
  @override
  State<AdminPlansScreen> createState() => _AdminPlansScreenState();
}

class _AdminPlansScreenState extends State<AdminPlansScreen> {
  final _api = sl<ApiService>();
  List<Map<String, dynamic>> _plans = [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() { _loading = true; _error = null; });
    try {
      final raw = await _api.adminGetPlans();
      if (!mounted) return;
      setState(() { _plans = raw.map((e) => Map<String, dynamic>.from(e)).toList(); _loading = false; });
    } catch (e) {
      if (!mounted) return;
      setState(() { _error = '$e'; _loading = false; });
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<OttColors>()!;
    return Scaffold(
      backgroundColor: colors.background,
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _openEditor(),
        icon: const Icon(Icons.add),
        label: const Text('New plan'),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? _ErrorView(message: _error!, onRetry: _load)
              : _plans.isEmpty
                  ? Center(child: Text('No subscription plans yet', style: TextStyle(color: colors.textSecondary)))
                  : ListView.builder(
                      padding: const EdgeInsets.all(16),
                      itemCount: _plans.length,
                      itemBuilder: (_, i) => _planCard(colors, _plans[i]),
                    ),
    );
  }

  Future<void> _openEditor([Map<String, dynamic>? plan]) async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => PlanEditScreen(plan: plan)),
    );
    if (saved == true) await _load();
  }

  Widget _planCard(OttColors colors, Map<String, dynamic> p) {
    final popular = p['isPopular'] == true;
    final active = p['isActive'] == true;
    final currency = (p['currency'] ?? 'INR').toString();
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(12),
        border: popular ? Border.all(color: colors.primary, width: 2) : null,
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Text((p['name'] ?? '').toString(), style: TextStyle(color: colors.textPrimary, fontWeight: FontWeight.bold, fontSize: 18)),
          const SizedBox(width: 8),
          if (popular)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(color: colors.primary, borderRadius: BorderRadius.circular(12)),
              child: const Text('POPULAR', style: TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.bold)),
            ),
          const Spacer(),
          Icon(active ? Icons.check_circle : Icons.cancel, color: active ? Colors.green : colors.textSecondary, size: 18),
          IconButton(icon: Icon(Icons.edit, color: colors.textSecondary, size: 18), onPressed: () => _openEditor(p)),
        ]),
        Text('$currency ${p['price'] ?? 0}/${p['billingCycle'] ?? 'month'}', style: TextStyle(color: colors.primary, fontSize: 22, fontWeight: FontWeight.bold)),
        if ((p['description'] ?? '').toString().isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(p['description'].toString(), style: TextStyle(color: colors.textSecondary, fontSize: 13)),
        ],
        const SizedBox(height: 12),
        _feature('Profiles', '${p['maxProfiles'] ?? 1}', colors),
        _feature('Streams', '${p['maxStreams'] ?? 1}', colors),
        _feature('Downloads', p['allowDownloads'] == true ? 'Yes' : 'No', colors),
        _feature('4K UHD', p['allowUhd'] == true ? 'Yes' : 'No', colors),
      ]),
    );
  }

  Widget _feature(String label, String value, OttColors colors) => Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: Row(children: [
          Text(label, style: TextStyle(color: colors.textSecondary, fontSize: 13)),
          const Spacer(),
          Text(value, style: TextStyle(color: colors.textPrimary, fontSize: 13, fontWeight: FontWeight.w500)),
        ]),
      );
}

class _ErrorView extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;
  const _ErrorView({required this.message, required this.onRetry});
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<OttColors>()!;
    return Center(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.cloud_off, color: colors.textSecondary, size: 44),
        const SizedBox(height: 12),
        Padding(padding: const EdgeInsets.symmetric(horizontal: 24), child: Text(message, textAlign: TextAlign.center, style: TextStyle(color: colors.textSecondary))),
        const SizedBox(height: 12),
        ElevatedButton(onPressed: onRetry, child: const Text('Retry')),
      ]),
    );
  }
}
