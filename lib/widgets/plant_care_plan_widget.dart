import 'package:flutter/material.dart';
import '../app/app_constants.dart';
import '../app/app_text_styles.dart';
import '../models/plant_care_models.dart';
import '../services/plant_care_service.dart';
import '../views/plant_care_content_screen.dart';
import 'liquid_glass_instruction_card.dart';
import 'plant_care_educational_photo.dart';

class PlantCarePlanWidget extends StatefulWidget {
  final String userId;
  final int refreshVersion;
  const PlantCarePlanWidget({super.key, required this.userId, this.refreshVersion = 0});
  @override
  State<PlantCarePlanWidget> createState() => _PlantCarePlanWidgetState();
}

class _PlantCarePlanWidgetState extends State<PlantCarePlanWidget> with WidgetsBindingObserver {
  static const green = Color(0xFF063F20);
  static const gold = Color(0xFFFFB72B);
  late Future<CareJson> future;
  String? selectedWeek;

  void load() { future = PlantCareService.request(widget.userId, 'GET_PROGRAMME'); }
  @override
  void initState() { super.initState(); WidgetsBinding.instance.addObserver(this); load(); }
  @override
  void dispose() { WidgetsBinding.instance.removeObserver(this); super.dispose(); }
  @override
  void didUpdateWidget(covariant PlantCarePlanWidget old) {
    super.didUpdateWidget(old);
    if (old.userId != widget.userId) selectedWeek = null;
    if (old.userId != widget.userId || old.refreshVersion != widget.refreshVersion) load();
  }
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) setState(load);
  }

  Widget panel(Widget child) => LiquidGlassInstructionCard(
    radius: 24, minHeight: 0, padding: const EdgeInsets.all(16), child: child,
  );

  Widget activity(CareJson a) {
    final completed = a['status'] == 'COMPLETED';
    final spray = a['taskType'] == 'SPRAY';
    final knowMore = a['hasKnowMore'] == true && a['reviewStatus'] == 'APPROVED';
    final statusColor = completed ? green : AppColors.textSecondary;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: panel(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(width: 40, height: 40,
            decoration: BoxDecoration(color: completed ? const Color(0xFFEAF8EF) : const Color(0xFFFFF2D7), borderRadius: BorderRadius.circular(14)),
            child: Icon(completed ? Icons.check_circle_rounded : spray ? Icons.water_drop_outlined : Icons.eco_outlined, color: green, size: 21)),
          const SizedBox(width: 12),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(careText(a['title']), style: AppTextStyles.title.copyWith(color: green)),
            const SizedBox(height: 4),
            Text(careStatus(a['status']), style: AppTextStyles.small.copyWith(color: statusColor, fontWeight: FontWeight.w700)),
            if (a['nextInSequence'] == true) Text('Next spray in sequence', style: AppTextStyles.caption.copyWith(color: green)),
          ])),
          if (knowMore) IconButton(tooltip: 'Know more', icon: const Icon(Icons.info_outline, color: green),
            onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => PlantCareContentScreen(userId: widget.userId, contentId: careText(a['contentId']))))),
        ]),
        educationalPhoto(a['educationalImageUrl'], height: 136, width: double.infinity),
        if (completed && careText(a['completionMessage']).isNotEmpty)
          Text(careText(a['completionMessage']), style: AppTextStyles.body.copyWith(color: AppColors.textSecondary)),
      ])),
    );
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<CareJson>(
    key: ValueKey(widget.userId), future: future, builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done) return const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator(color: green)));
      if (snapshot.hasError) return panel(TextButton(onPressed: () => setState(load), child: const Text('Garden care plan unavailable. Retry')));
      final data = snapshot.data ?? <String, dynamic>{};
      if (data['programmeStatus'] == 'REVIEW_REQUIRED') return panel(const Text('Your garden care plan is being reviewed.'));
      final weeks = careList(data['weeks']);
      if (weeks.isEmpty) return panel(const Text('Your garden care plan is not available yet.'));
      final done = weeks.where((w) => w['status'] == 'COMPLETED').length;
      final carried = careList(data['carriedForwardActivities']);
      final sequence = careMap(data['spraySequence']);
      final current = careText(data['currentWeek']);
      final week = weeks.firstWhere((w) => careText(w['week']) == (selectedWeek ?? current), orElse: () => weeks.firstWhere((w) => careText(w['week']) == current, orElse: () => weeks.first));
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        panel(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('My 8-Week Plant Care Plan', style: AppTextStyles.cardTitle.copyWith(color: green)),
          const SizedBox(height: 8),
          if (data['programmeStatus'] == 'ACTIVE') Text('Cycle ${careText(data['programmeCycle'])} • Week $current', style: AppTextStyles.body.copyWith(color: green)),
          const SizedBox(height: 10),
          Text('$done of ${weeks.length} planned stages completed', style: AppTextStyles.small),
          const SizedBox(height: 8),
          ClipRRect(borderRadius: BorderRadius.circular(6), child: LinearProgressIndicator(value: done / weeks.length, minHeight: 7, color: green, backgroundColor: const Color(0xFFEAF8EF))),
          if (sequence['eligibilityMode'] == 'ELIGIBLE_VISIT') ...[
            const SizedBox(height: 12),
            const Text('Sprays follow eligible visits in sequence. The first programme visit has no spray.', style: AppTextStyles.small),
          ],
          if (data['cycleExtended'] == true) const Text('Your care cycle continues until pending work is resolved.', style: AppTextStyles.small),
          if (data['programmeStatus'] == 'NOT_STARTED') const Text('Your programme has not started yet. This is a reference plan.', style: AppTextStyles.small),
        ])),
        const SizedBox(height: 20),
        Text('Weekly Schedule', style: AppTextStyles.sectionTitle.copyWith(color: green)),
        const SizedBox(height: 12),
        SizedBox(height: 108, child: ListView.separated(
          scrollDirection: Axis.horizontal, itemCount: weeks.length,
          separatorBuilder: (_, __) => const SizedBox(width: 10),
          itemBuilder: (context, index) {
            final w = weeks[index];
            final id = careText(w['week']);
            final active = id == careText(week['week']);
            return SizedBox(width: 98, child: Semantics(selected: active, button: true, child: InkWell(
              borderRadius: BorderRadius.circular(24), onTap: () => setState(() => selectedWeek = id),
              child: LiquidGlassInstructionCard(radius: 24, minHeight: 0, padding: const EdgeInsets.all(8), child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                Icon(w['status'] == 'COMPLETED' ? Icons.check_circle_rounded : Icons.calendar_today_rounded, size: 18, color: active ? gold : green),
                const SizedBox(height: 6),
                Text('Week $id', style: AppTextStyles.body.copyWith(color: active ? green : AppColors.textSecondary, fontWeight: FontWeight.w800)),
                const SizedBox(height: 4),
                Text(careStatus(w['status']), textAlign: TextAlign.center, maxLines: 2, style: AppTextStyles.caption.copyWith(color: active ? green : AppColors.textSecondary)),
                if (active) ...[const SizedBox(height: 5), Container(width: 24, height: 3, decoration: BoxDecoration(color: gold, borderRadius: BorderRadius.circular(3)))],
              ])),
            )));
          },
        )),
        const SizedBox(height: 18),
        Text('Week ${careText(week['week'])}${careText(week['title']).isEmpty ? '' : ' – ${careText(week['title'])}'}', style: AppTextStyles.sectionTitle.copyWith(color: green)),
        const SizedBox(height: 12),
        for (final a in careList(week['activities'])) activity(a),
        if (carried.isNotEmpty) ...[
          Text('Rescheduled care', style: AppTextStyles.sectionTitle.copyWith(color: green)),
          const SizedBox(height: 12),
          for (final a in carried) activity(a),
        ],
      ]);
    },
  );
}
