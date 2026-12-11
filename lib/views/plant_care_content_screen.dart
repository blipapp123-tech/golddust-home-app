import '../widgets/plant_care_educational_photo.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import '../services/plant_care_service.dart';
import '../models/plant_care_models.dart';
class PlantCareContentScreen extends StatefulWidget {
  final String userId, contentId;
  const PlantCareContentScreen({super.key, required this.userId, required this.contentId});
  @override State<PlantCareContentScreen> createState() => _PlantCareContentScreenState();
}
class _PlantCareContentScreenState extends State<PlantCareContentScreen> {
  late Future<CareJson> future;
  @override void initState() { super.initState(); future=PlantCareService.request(widget.userId,'GET_ACTIVITY_CONTENT',{'contentId':widget.contentId}); }
  @override Widget build(BuildContext context) => Scaffold(appBar:AppBar(title:const Text('The science behind your garden care')),body:FutureBuilder<CareJson>(future:future,builder:(context,s){
    if(s.connectionState!=ConnectionState.done) return const Center(child:CircularProgressIndicator());
    if(s.hasError) return const Center(child:Text('Care information is unavailable.'));
    final c=careMap(s.data?['content']);
    if(c['reviewStatus']!='APPROVED') return const Center(child:Padding(padding:EdgeInsets.all(24),child:Text('Scientific information is awaiting horticultural review.')));
    return ListView(padding:const EdgeInsets.all(20),children:[Text(careText(c['title']),style:Theme.of(context).textTheme.headlineSmall),const SizedBox(height:12),Text(careText(c['category'])),educationalPhoto(c['educationalImageUrl'],height:220,width:double.infinity),const SizedBox(height:12),Text(careText(c['scientificTitle']),style:Theme.of(context).textTheme.titleMedium),const SizedBox(height:12),Text(careText(c['scientificExplanation'])),const SizedBox(height:20),const Text('Scientific references'),for(final r in careList(c['references'])) TextButton(onPressed:() async {final u=Uri.tryParse(careText(r['url']));if(u!=null&&u.scheme=='https') await launchUrl(u,mode:LaunchMode.externalApplication);},child:Text(careText(r['title']))),Text(careText(s.data?['disclaimer']))]);
  }));
}
