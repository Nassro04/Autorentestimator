import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart'; // Import for kIsWeb
import 'package:multicast_dns/multicast_dns.dart'; // Import multicast_dns
import 'api_service.dart';
import 'dart:ui';
import 'dart:math';
import 'dart:io';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with SingleTickerProviderStateMixin {
  final ApiService _api = ApiService();
  
  // ... existing variables ...
  Map<String, dynamic> _hierarchy = {};
  List<String> _makes = [];
  List<String> _models = []; 
  List<String> _fuelTypes = [];
  List<String> _vehicleTypes = []; 
  List<String> _cities = []; 
  List<String> _states = []; 
  
  // Selections
  String? _selectedMake;
  String? _selectedModel;
  double _selectedYear = 2022;
  double _minYear = 2010;
  double _maxYear = 2025;
  String? _selectedFuel;
  String? _selectedVehicleType; 
  String? _selectedCity; 
  String? _selectedState; 
  
  // State
  bool _isLoadingInfo = true;
  bool _isEstimating = false;

  double? _estimatedPrice;
  double? _confidenceScore;
  
  @override
  void initState() {
    super.initState();
    // Don't call _loadInfo() here directly to avoid race with _startDiscovery updates
    _startDiscovery(); 
  }

  // Auto-Discovery Logic (Pure Dart)
  Future<void> _startDiscovery() async {
    if (kIsWeb) {
      print('⚠️ Auto-discovery skipped on Web (not supported via mDNS). Using localhost.');
      ApiService.baseUrl = 'http://127.0.0.1:8000';
      _loadInfo(); // Load info once for Web
      
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
           ScaffoldMessenger.of(context).showSnackBar(
             const SnackBar(content: Text('Web: Using localhost:8000.')),
           );
        }
      });
      return;
    }
    
    // For Mobile/Desktop: Attempt default load first, then discovery
    _loadInfo();

    const String name = '_http._tcp.local';
    final MDnsClient client = MDnsClient();

    try {
      print('🔍 Starting auto-discovery (Pure Dart)...');
      await client.start();
      
      // Look for PTR records
      await for (final PtrResourceRecord ptr in client.lookup<PtrResourceRecord>(ResourceRecordQuery.serverPointer(name))) {
        print('🔎 Found PTR: ${ptr.domainName}');
        
        // Look for SRV records to get Port and Target
        await for (final SrvResourceRecord srv in client.lookup<SrvResourceRecord>(ResourceRecordQuery.service(ptr.domainName))) {
           print('📌 Found SRV: ${srv.target}:${srv.port}');
           
           // Look for IP records for the target
           await for (final IPAddressResourceRecord ip in client.lookup<IPAddressResourceRecord>(ResourceRecordQuery.addressIPv4(srv.target))) {
             print('📍 Found IP: ${ip.address.address}');
             
             // Check if it matches our expected service (Port 8000 is a good hint, or name)
             if (srv.port == 8000 || ptr.domainName.contains('AutoRentAPI')) {
               final newUrl = 'http://${ip.address.address}:${srv.port}';
               print('🔗 Found AutoRent Backend! Updating URL to: $newUrl');
               
               setState(() {
                 ApiService.baseUrl = newUrl;
                 _isLoadingInfo = true;
               });
               
               if (mounted) {
                 ScaffoldMessenger.of(context).showSnackBar(
                   SnackBar(content: Text('Auto-connected to backend at $newUrl')),
                 );
               }
               
               _loadInfo();
               client.stop();
               return; // Stop after finding one
             }
           }
        }
      }
    } catch (e) {
      print('❌ Discovery failed: $e');
    } finally {
      client.stop();
    }
  }

  Future<void> _loadInfo() async {
    try {
      final data = await _api.getInfo();
      print('API Info Keys: ${data.keys}'); // Debug
      print('Hierarchy Keys: ${data['hierarchy'].keys}'); // Debug
      setState(() {
        _hierarchy = Map<String, dynamic>.from(data['hierarchy']);
        _fuelTypes = List<String>.from(data['fuel_types']);
        _vehicleTypes = List<String>.from(data['vehicle_types']); // New
        _cities = List<String>.from(data['cities']); // New
        _states = List<String>.from(data['states']); // New
        
        _makes = _hierarchy.keys.toList()..sort();
        
        // Defaults
        // Initialize State->City Map
        final locations = _hierarchy['locations'] ?? {};
        
        // Defaults
        if (_makes.isNotEmpty) {
          _updateMake(_makes[0]);
        }
        if (_fuelTypes.isNotEmpty) _selectedFuel = _fuelTypes[0];
        if (_vehicleTypes.isNotEmpty) _selectedVehicleType = _vehicleTypes[0];
        
        if (_states.isNotEmpty) {
           // Default state
           String defaultState = _states.contains('NY') ? 'NY' : _states[0];
           _updateState(defaultState);
        }
        
        _isLoadingInfo = false;
      });
    } catch (e) {
      print('❌ Failed to load info: $e');
      if (mounted) {
        setState(() {
          _isLoadingInfo = false;
          // Do NOT use fallback data. It confuses the user.
          _makes = [];
          
          ScaffoldMessenger.of(context).showSnackBar(
             SnackBar(content: Text('Failed to connect: $e. Check backend!')),
          );
        });
      }
    }
  }

  void _updateState(String? state) {
    if (state == null) return;
    setState(() {
      _selectedState = state;
      
      // Filter Cities
      final locations = _hierarchy['locations'];
      if (locations != null && locations[state] != null) {
        _cities = List<String>.from(locations[state]);
      } else {
        // Fallback if no hierarchy, show all or filtered
        // For now, if no hierarchy, maybe show nothing or keep previous?
        // Let's assume hierarchy exists if states exist.
        _cities = []; 
      }
      
      // Auto-select first city
      if (_cities.isNotEmpty) {
        _selectedCity = _cities.contains('New York') ? 'New York' : _cities[0];
      } else {
        _selectedCity = null;
      }
    });
  }

  void _updateMake(String? make) {
    if (make == null) return;
    setState(() {
      _selectedMake = make;
      
      // Update Models
      final makeData = _hierarchy[make];
      if (makeData != null) {
        _models = List<String>.from(makeData['models']);
        
        // Update Years if available
        if (makeData['years'] != null) {
          List<int> years = List<int>.from(makeData['years']);
          if (years.isNotEmpty) {
            _minYear = years.reduce(min).toDouble();
            _maxYear = years.reduce(max).toDouble();
            // Clamp selected year
            if (_selectedYear < _minYear) _selectedYear = _minYear;
            if (_selectedYear > _maxYear) _selectedYear = _maxYear;
          }
        }
      } else {
        _models = [];
      }

      // Reset Model
      if (_models.isNotEmpty) {
        _selectedModel = _models[0];
      } else {
        _selectedModel = null;
      }
    });
  }

  Future<void> _estimate() async {
    setState(() {
      _isEstimating = true;
      _estimatedPrice = null;
    });

    try {
      final result = await _api.predictPrice(
        make: _selectedMake ?? '',
        model: _selectedModel ?? '',
        year: _selectedYear.round(),
        fuelType: _selectedFuel ?? '',
        vehicleType: _selectedVehicleType ?? '', // New
        city: _selectedCity ?? '', // New
        state: _selectedState ?? '', // New
      );
      setState(() {
        _estimatedPrice = result['price'];
        _confidenceScore = result['confidence'];
      });
    } catch (e) {
      print('❌ Prediction failed: $e');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed: $e')),
      );
    } finally {
      setState(() {
        _isEstimating = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      extendBodyBehindAppBar: true, // Allow body to go behind AppBar
      appBar: AppBar(
        title: const Text('AutoRent Estimator', style: TextStyle(fontWeight: FontWeight.bold)),
        backgroundColor: Colors.transparent,
        elevation: 0,
        centerTitle: true,
        actions: [
          IconButton(
            icon: const Icon(Icons.settings),
            onPressed: _showSettings,
          )
        ],
      ),
      body: Stack(
        children: [
          // 1. Background (Gradient blobs)
          Positioned(
            top: -100,
            left: -100,
            child: Container(
              width: 300,
              height: 300,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: const Color(0xFF6C63FF).withOpacity(0.5),
              ),
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 50, sigmaY: 50),
                child: Container(color: Colors.transparent),
              ),
            ),
          ),
          Positioned(
            bottom: -50,
            right: -50,
            child: Container(
              width: 250,
              height: 250,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: const Color(0xFF03DAC6).withOpacity(0.4),
              ),
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 50, sigmaY: 50),
                child: Container(color: Colors.transparent),
              ),
            ),
          ),
          
          // 2. Content
          SafeArea(
            child: _isLoadingInfo 
              ? const Center(child: CircularProgressIndicator())
              : Padding(
                padding: const EdgeInsets.all(24.0),
                child: Column(
                  children: [
                    Expanded(
                      child: SingleChildScrollView(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const SizedBox(height: 100), // More space for AppBar
                            
                            // Form Card (Glassy)
                            Container(
                              padding: const EdgeInsets.all(24),
                              decoration: BoxDecoration(
                                color: Colors.white.withOpacity(0.1),
                                borderRadius: BorderRadius.circular(24),
                                border: Border.all(color: Colors.white.withOpacity(0.2)),
                                boxShadow: [
                                  BoxShadow(
                                    color: Colors.black.withOpacity(0.2),
                                    blurRadius: 20,
                                    offset: const Offset(0, 10),
                                  )
                                ],
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  _buildDropdown('Make', _makes, _selectedMake, (val) => _updateMake(val)),
                                  const SizedBox(height: 20),
                                  _buildDropdown('Model', _models, _selectedModel, (val) => setState(() => _selectedModel = val)),
                                  const SizedBox(height: 20),
                                  
                                  // Year Slider
                                  const Text('Year', style: TextStyle(color: Colors.white70)),
                                  Row(
                                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                    children: [
                                      Text('${_minYear.round()}', style: const TextStyle(color: Colors.white38)),
                                      Text('${_selectedYear.round()}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                                      Text('${_maxYear.round()}', style: const TextStyle(color: Colors.white38)),
                                    ],
                                  ),
                                  Slider(
                                    value: _selectedYear,
                                    min: _minYear,
                                    max: _maxYear,
                                    divisions: (_maxYear - _minYear).toInt() > 0 ? (_maxYear - _minYear).toInt() : 1,
                                    activeColor: Theme.of(context).primaryColor,
                                    onChanged: (val) => setState(() => _selectedYear = val),
                                  ),
                                  


                                  const SizedBox(height: 20),
                                  
                                  // New Dropdowns Row 1
                                  Row(
                                    children: [
                                      Expanded(
                                        child: _buildDropdown('Vehicle Type', _vehicleTypes, _selectedVehicleType, (val) => setState(() => _selectedVehicleType = val)),
                                      ),
                                      const SizedBox(width: 16),
                                      Expanded(
                                        child: _buildDropdown('State', _states, _selectedState, (val) => _updateState(val)),
                                      ),
                                    ],
                                  ),
                                  
                                  const SizedBox(height: 20),
                                  
                                  // New Dropdowns Row 2
                                  _buildDropdown('City', _cities, _selectedCity, (val) => setState(() => _selectedCity = val)),
                                  
                                  const SizedBox(height: 20),
                                  
                                  const Text('Fuel Type', style: TextStyle(color: Colors.white70)),
                                  const SizedBox(height: 10),
                                  Wrap(
                                    spacing: 10,
                                    children: _fuelTypes.map((fuel) {
                                      final isSelected = _selectedFuel == fuel;
                                      return ChoiceChip(
                                        label: Text(fuel),
                                        selected: isSelected,
                                        onSelected: (selected) => setState(() => _selectedFuel = fuel),
                                        selectedColor: Theme.of(context).primaryColor,
                                        backgroundColor: Colors.white10,
                                        labelStyle: TextStyle(color: isSelected ? Colors.white : Colors.white70),
                                      );
                                    }).toList(),
                                  ),
                                ],
                              ),
                            ),
                            
                            const SizedBox(height: 40),

                            // Estimate Button
                            if (!_isEstimating && _estimatedPrice == null)
                              ElevatedButton(
                                onPressed: _estimate,
                                style: ElevatedButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(vertical: 20),
                                  backgroundColor: Theme.of(context).primaryColor,
                                  foregroundColor: Colors.white,
                                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                                  elevation: 10,
                                  shadowColor: Theme.of(context).primaryColor.withOpacity(0.5),
                                ),
                                child: const Text('Estimate Rate', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                              ),
                              
                            // Loading State
                            if (_isEstimating)
                              const Center(child: CircularProgressIndicator()),
                              
                            // Result Card
                            if (_estimatedPrice != null)
                              Container(
                                margin: const EdgeInsets.only(top: 20),
                                padding: const EdgeInsets.all(24),
                                decoration: BoxDecoration(
                                  gradient: const LinearGradient(
                                    colors: [Color(0xFF6C63FF), Color(0xFF4B42B0)],
                                    begin: Alignment.topLeft,
                                    end: Alignment.bottomRight,
                                  ),
                                  borderRadius: BorderRadius.circular(24),
                                  boxShadow: [
                                    BoxShadow(
                                      color: const Color(0xFF6C63FF).withOpacity(0.4),
                                      blurRadius: 20,
                                      offset: const Offset(0, 10),
                                    )
                                  ],
                                ),
                                child: Column(
                                  children: [
                                    const Text('Estimated Rate', style: TextStyle(color: Colors.white70)),
                                    const SizedBox(height: 10),
                                    Text(
                                      '\$${_estimatedPrice!.toStringAsFixed(0)} / day',
                                      style: const TextStyle(fontSize: 36, fontWeight: FontWeight.bold, color: Colors.white),
                                    ),
                                    const SizedBox(height: 10),
                                    Text(
                                      'Confidence: ${_confidenceScore?.toStringAsFixed(1)}%',
                                      style: const TextStyle(fontSize: 16, color: Colors.white54),
                                    ),
                                    const SizedBox(height: 10),
                                    TextButton.icon(
                                      onPressed: () => setState(() => _estimatedPrice = null),
                                      icon: const Icon(Icons.refresh, color: Colors.white70),
                                      label: const Text('New Estimate', style: TextStyle(color: Colors.white70)),
                                    )
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ),
        ],
      ),
    );
  }

  void _showSettings() {
    final TextEditingController ipController = TextEditingController(text: ApiService.baseUrl);

    showDialog(
      context: context,
      builder: (context) {
        return AlertDialog(
          backgroundColor: const Color(0xFF1E1E2C),
          title: const Text('Settings', style: TextStyle(color: Colors.white)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Enter Backend URL:',
                style: TextStyle(color: Colors.white70),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: ipController,
                style: const TextStyle(color: Colors.white),
                decoration: InputDecoration(
                  hintText: 'http://192.168.x.x:8000',
                  hintStyle: const TextStyle(color: Colors.white38),
                  filled: true,
                  fillColor: Colors.black26,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel', style: TextStyle(color: Colors.white54)),
            ),
            ElevatedButton(
              onPressed: () {
                setState(() {
                  ApiService.baseUrl = ipController.text.trim();
                  _isLoadingInfo = true;
                });
                Navigator.pop(context);
                _loadInfo(); // Reload data with new URL
              },
              style: ElevatedButton.styleFrom(backgroundColor: Theme.of(context).primaryColor),
              child: const Text('Save'),
            ),
          ],
        );
      },
    );
  }

  Widget _buildDropdown(String label, List<String> items, String? selected, Function(String?) onChanged) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: const TextStyle(color: Colors.white70)),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          decoration: BoxDecoration(
            color: Colors.white10,
            borderRadius: BorderRadius.circular(12),
          ),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              value: items.contains(selected) ? selected : null, // Safely handle value not in items
              isExpanded: true,
              dropdownColor: const Color(0xFF1E1E2C),
              icon: const Icon(Icons.keyboard_arrow_down, color: Colors.white70),
              style: const TextStyle(color: Colors.white),
              items: items.toSet().toList().map((item) {
                return DropdownMenuItem(value: item, child: Text(item));
              }).toList(),
              onChanged: onChanged,
            ),
          ),
        ),
      ],
    );
  }
}
