import 'package:flutter/material.dart';
import '../models/plant_care_models.dart';
import '../services/plant_care_service.dart';
import '../widgets/garden_activity_feed.dart';
class GardenActivityHistoryScreen extends StatefulWidget {
  final String userId;
  const GardenActivityHistoryScreen({super.key,required this.userId});
  @override State<GardenActivityHistoryScreen> createState()=>_GardenActivityHistoryScreenState();
}
class _GardenActivityHistoryScreenState extends State<GardenActivityHistoryScreen> {
  final List<CareJson> visits=[]; String? cursor; bool more=true, busy=false, failed=false;
  @override void initState(){super.initState();load();}
  Future<void> load({bool reset=false}) async {
    if(busy)return;
    setState((){busy=true;failed=false;if(reset){visits.clear();cursor=null;more=true;}});
    try{final d=await PlantCareService.request(widget.userId,'GET_ACTIVITY_HISTORY',{'limit':10,if(cursor!=null)'cursor':cursor});if(!mounted)return;setState((){visits.addAll(careList(d['visits']));cursor=d['nextCursor']?.toString();more=d['hasMore']==true&&cursor!=null;});}catch(_){if(mounted)setState(()=>failed=true);}finally{if(mounted)setState(()=>busy=false);}
  }
  @override Widget build(BuildContext context)=>Scaffold(appBar:AppBar(title:const Text('My Garden Journey')),body:RefreshIndicator(onRefresh:()=>load(reset:true),child:ListView(physics:const AlwaysScrollableScrollPhysics(),padding:const EdgeInsets.all(16),children:[for(final v in visits)GardenVisitCard(visit:v,userId:widget.userId),if(busy)const Center(child:CircularProgressIndicator()),if(failed)TextButton(onPressed:()=>load(),child:const Text('Unable to load. Retry')),if(!busy&&!failed&&more)TextButton(onPressed:()=>load(),child:const Text('Load more')),if(!busy&&!failed&&visits.isEmpty&&!more)const Text('No recorded garden activities yet.')])));
}
