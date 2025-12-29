import 'dart:convert';
import 'package:http/http.dart' as http;

class ApiService {
  // Use http://10.0.2.2:8000 for Android Emulator
  // Use http://127.0.0.1:8000 for iOS Simulator / Windows / Web
  // Use your machine's IP (e.g., 192.168.x.x) for physical device testing
  static String baseUrl = 'http://192.168.0.165:8000'; // Now mutable 

  Future<Map<String, dynamic>> getInfo() async {
    try {
      final response = await http.get(Uri.parse('$baseUrl/info'));
      if (response.statusCode == 200) {
        return json.decode(response.body);
      } else {
        throw Exception('Failed to load info: ${response.statusCode}');
      }
    } catch (e) {
      throw Exception('Failed to connect to API: $e');
    }
  }

  Future<Map<String, dynamic>> predictPrice({
    required String make,
    required String model,
    required int year,
    required String fuelType,
    required String vehicleType,
    required String city,
    required String state,
  }) async {
    try {
      final response = await http.post(
        Uri.parse('$baseUrl/predict'),
        headers: {'Content-Type': 'application/json'},
        body: json.encode({
          'make': make,
          'model': model,
          'year': year,
          'fuel_type': fuelType,
          'vehicle_type': vehicleType,
          'city': city,
          'state': state,
          // Defaults for hidden fields
          'rating': 5.0,
          'renter_trips_taken': 10,
          'review_count': 5,
        }),
      );

      if (response.statusCode == 200) {
        final data = json.decode(response.body);
        return {
          'price': data['estimated_price'],
          'confidence': data['confidence_score']
        };
      } else {
        throw Exception('Failed to predict: ${response.statusCode}');
      }
    } catch (e) {
      throw Exception('Failed to connect to API: $e');
    }
  }
}
