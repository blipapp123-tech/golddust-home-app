import 'package:flutter/material.dart';
import '../models/plant_care_models.dart';

Widget educationalPhoto(dynamic value, {double height=100, double? width}) {
  final url=careText(value); final uri=Uri.tryParse(url);
  if(uri==null || uri.scheme!='https' || uri.host.isEmpty) return const SizedBox.shrink();
  return Padding(padding:const EdgeInsets.only(top:6,bottom:6),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
    ClipRRect(borderRadius:BorderRadius.circular(8),child:Image.network(url,height:height,width:width,fit:BoxFit.cover,errorBuilder:(_,__,___)=>const SizedBox.shrink())),
    const Text('Illustrative image',style:TextStyle(fontSize:10,color:Colors.grey)),
  ]));
}
