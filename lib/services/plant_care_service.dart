import 'dart:convert';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:http/http.dart' as http;
import '../models/plant_care_models.dart';

class PlantCareService {
  static const endpoint = 'https://q3tshonhvg.execute-api.ap-south-1.amazonaws.com/default/consumerGetPlantCareProgramme';
  static Future<CareJson> request(String userId, String action, [CareJson? args]) async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null || userId.trim().isEmpty) throw StateError('Sign in to see your garden care.');
    final token = await user.getIdToken();
    if (token == null || token.isEmpty) throw StateError('Sign in again to see your garden care.');
    final res = await http.post(Uri.parse(endpoint), headers: {'Content-Type':'application/json', 'Authorization':'Bearer $token'}, body: jsonEncode({...?args, 'action':action, 'userID':userId.trim()})).timeout(const Duration(seconds: 20));
    if (FirebaseAuth.instance.currentUser?.uid != user.uid) throw StateError('Session changed');
    final body = careMap(jsonDecode(utf8.decode(res.bodyBytes)));
    print('PLANT_CARE_DEBUG: action=$action HTTP=${res.statusCode} success=${body["success"]} code=${body["code"]}');
    if (res.statusCode != 200 || body['success'] != true || body['demo'] == true) throw StateError('Garden care is temporarily unavailable.');
    return careMap(body['data']);
  }
}
