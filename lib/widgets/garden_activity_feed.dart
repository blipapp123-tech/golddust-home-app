import 'plant_care_educational_photo.dart';
import 'package:flutter/material.dart';
import '../app/app_text_styles.dart';
import 'liquid_glass_instruction_card.dart';
import '../models/plant_care_models.dart';
import '../services/plant_care_service.dart';
import '../views/plant_care_content_screen.dart';
import '../views/garden_activity_history_screen.dart';
const gardenGreen=Color(0xFF063F20);
class GardenVisitCard extends StatelessWidget {
  final CareJson visit; final String userId;
  final bool showCustomerPhotos;
  const GardenVisitCard({super.key,required this.visit,required this.userId,this.showCustomerPhotos=true});
  @override Widget build(BuildContext context) {
    final photos=showCustomerPhotos ? carePhotos(visit['visitPhotos']) : const <String>[];
    final activities=careList(visit['activities']).where((a)=>a['status']=='COMPLETED');
    return Padding(padding:const EdgeInsets.symmetric(vertical:6),child:LiquidGlassInstructionCard(radius:24,minHeight:0,padding:const EdgeInsets.all(14),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
      Text(careText(visit['visitDate']).isEmpty?careText(visit['dueDate']):careText(visit['visitDate']),style:const TextStyle(color:gardenGreen,fontWeight:FontWeight.bold)),
      Text('Week ${careText(visit['programmeWeek'])} • ${careText(visit['maaliName'])}'),
      if(photos.isNotEmpty) SizedBox(height:140,child:ListView(scrollDirection:Axis.horizontal,children:[for(final url in photos) Padding(padding:const EdgeInsets.all(4),child:Image.network(url,width:180,fit:BoxFit.cover,errorBuilder:(_,__,___)=>const Icon(Icons.image_not_supported)))])),
      for(final a in activities) Padding(padding:const EdgeInsets.only(top:12),child:Row(crossAxisAlignment:CrossAxisAlignment.start,children:[Icon(a['taskType']=='SPRAY'?Icons.water_drop_outlined:Icons.check_circle,color:gardenGreen),const SizedBox(width:10),Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[Text(careText(a['title']),style:const TextStyle(fontWeight:FontWeight.w600)),Text(careText(a['completionMessage'])),educationalPhoto(a['educationalImageUrl'],height:110,width:180),if(showCustomerPhotos) for(final url in carePhotos(a['activityPhotos'])) Image.network(url,height:100,fit:BoxFit.cover,errorBuilder:(_,__,___)=>const SizedBox.shrink()),if(a['hasKnowMore']==true && a['reviewStatus']=='APPROVED') TextButton(onPressed:()=>Navigator.push(context,MaterialPageRoute(builder:(_)=>PlantCareContentScreen(userId:userId,contentId:careText(a['contentId'])))),child:const Text('Know more'))]))])),
    ])));
  }
}
class GardenActivityFeed extends StatefulWidget {
  final String userId; final int refreshVersion;
  const GardenActivityFeed({super.key,required this.userId,this.refreshVersion=0});
  @override State<GardenActivityFeed> createState()=>_GardenActivityFeedState();
}
class _GardenActivityFeedState extends State<GardenActivityFeed> with WidgetsBindingObserver {
  late Future<CareJson> future;
  void load(){future=PlantCareService.request(widget.userId,'GET_HOME_FEED');}
  @override void initState(){super.initState();WidgetsBinding.instance.addObserver(this);load();}
  @override void dispose(){WidgetsBinding.instance.removeObserver(this);super.dispose();}
  @override void didUpdateWidget(covariant GardenActivityFeed old){super.didUpdateWidget(old);if(old.userId!=widget.userId||old.refreshVersion!=widget.refreshVersion)load();}
  @override void didChangeAppLifecycleState(AppLifecycleState state){if(state==AppLifecycleState.resumed&&mounted)setState(load);}
  @override Widget build(BuildContext context)=>FutureBuilder<CareJson>(key:ValueKey(widget.userId),future:future,builder:(context,s){
    if(s.connectionState!=ConnectionState.done)return const SizedBox.shrink();
    if(s.hasError)return TextButton(onPressed:()=>setState(load),child:const Text('Garden activity feed unavailable. Retry'));
    final visits=careList(s.data?['visits']);
    return Padding(padding:const EdgeInsets.symmetric(horizontal:16),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[Row(children:[const Expanded(child:Text('My Garden Journey',style:AppTextStyles.sectionTitle)),TextButton(onPressed:()=>Navigator.push(context,MaterialPageRoute(builder:(_)=>GardenActivityHistoryScreen(userId:widget.userId))),child:const Text('View all'))]),if(visits.isEmpty)const Text('Your completed garden care activities will appear here.'),for(final v in visits)GardenVisitCard(visit:v,userId:widget.userId,showCustomerPhotos:false)]));
  });
}
