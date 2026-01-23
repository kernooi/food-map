import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'dashboard.dart';
import 'profile_tab.dart';

class MainShell extends StatefulWidget {
  const MainShell({super.key});

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  int _index = 0;

  @override
  Widget build(BuildContext context) {
    const titles = ["Map", "Discover", "Saved", "Profile"];
    final tabs = [
      const MapTab(),
      const Dashboard(embedded: true),
      const SavedTab(),
      const ProfileTab(),
    ];

    return Scaffold(
      backgroundColor: const Color(0xFFFDF8F2),
      appBar: AppBar(
        title: Text(titles[_index]),
      ),
      body: IndexedStack(
        index: _index,
        children: tabs,
      ),
      bottomNavigationBar: BottomNavigationBar(
        currentIndex: _index,
        type: BottomNavigationBarType.fixed,
        onTap: (value) => setState(() => _index = value),
        items: const [
          BottomNavigationBarItem(
            icon: Icon(Icons.map_outlined),
            label: "Map",
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.explore_outlined),
            label: "Discover",
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.bookmark_border),
            label: "Saved",
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.person_outline),
            label: "Profile",
          ),
        ],
      ),
    );
  }
}

class MapTab extends StatefulWidget {
  const MapTab({super.key});

  @override
  State<MapTab> createState() => _MapTabState();
}

class _MapTabState extends State<MapTab> {
  static const _initialPosition = CameraPosition(
    target: LatLng(3.1390, 101.6869),
    zoom: 13.5,
  );

  static const String _mapStyle = '''
[
  { "elementType": "geometry", "stylers": [ { "color": "#f7f7f4" } ] },
  { "elementType": "labels.icon", "stylers": [ { "visibility": "off" } ] },
  { "elementType": "labels.text.fill", "stylers": [ { "color": "#6b6b6b" } ] },
  { "elementType": "labels.text.stroke", "stylers": [ { "color": "#f7f7f4" } ] },
  { "featureType": "administrative", "elementType": "geometry.stroke", "stylers": [ { "color": "#e0e0de" } ] },
  { "featureType": "poi", "stylers": [ { "visibility": "off" } ] },
  { "featureType": "road", "elementType": "geometry", "stylers": [ { "color": "#ffffff" } ] },
  { "featureType": "road", "elementType": "geometry.stroke", "stylers": [ { "color": "#e5e5e2" } ] },
  { "featureType": "road", "elementType": "labels.text.fill", "stylers": [ { "color": "#7a7a7a" } ] },
  { "featureType": "transit", "stylers": [ { "visibility": "off" } ] },
  { "featureType": "water", "elementType": "geometry", "stylers": [ { "color": "#dfeff7" } ] },
  { "featureType": "water", "elementType": "labels.text.fill", "stylers": [ { "color": "#7f9db0" } ] }
]
''';

  static const MethodChannel _placesChannel = MethodChannel('places_channel');

  final _searchController = TextEditingController();
  final _pageController = PageController(viewportFraction: 0.88);
  bool _mapReady = false;
  bool _mapTimedOut = false;
  Timer? _timeoutTimer;
  Key _mapKey = UniqueKey();
  GoogleMapController? _mapController;
  bool _locationEnabled = false;
  bool _requestingLocation = false;
  bool _searchingNearby = false;
  String? _locationError;
  LatLng? _userLatLng;
  List<_NearbyPlace> _places = [];
  _NearbyPlace? _selectedPlace;

  @override
  void initState() {
    super.initState();
    _startTimeout();
    _requestLocation();
  }

  @override
  void dispose() {
    _timeoutTimer?.cancel();
    _searchController.dispose();
    _pageController.dispose();
    super.dispose();
  }

  void _startTimeout() {
    _timeoutTimer?.cancel();
    _timeoutTimer = Timer(const Duration(seconds: 8), () {
      if (mounted && !_mapReady) {
        setState(() => _mapTimedOut = true);
      }
    });
  }

  void _retryMap() {
    setState(() {
      _mapReady = false;
      _mapTimedOut = false;
      _mapKey = UniqueKey();
    });
    _startTimeout();
  }

  Set<Marker> _buildMarkers() {
    if (_selectedPlace == null) return <Marker>{};
    return {
      Marker(
        markerId: MarkerId(_selectedPlace!.id),
        position: _selectedPlace!.position,
        infoWindow: InfoWindow(
          title: _selectedPlace!.name,
          snippet: _selectedPlace!.subtitle,
        ),
      ),
    };
  }

  Future<void> _requestLocation() async {
    setState(() {
      _requestingLocation = true;
      _locationError = null;
    });

    final serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) {
      setState(() {
        _requestingLocation = false;
        _locationEnabled = false;
        _locationError = "Location services are off.";
      });
      return;
    }

    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }

    if (permission == LocationPermission.denied) {
      setState(() {
        _requestingLocation = false;
        _locationEnabled = false;
        _locationError = "Location permission denied.";
      });
      return;
    }

    if (permission == LocationPermission.deniedForever) {
      setState(() {
        _requestingLocation = false;
        _locationEnabled = false;
        _locationError = "Location permission permanently denied.";
      });
      return;
    }

    setState(() {
      _requestingLocation = false;
      _locationEnabled = true;
    });
    await _updateUserLocation();
  }

  Future<void> _updateUserLocation() async {
    try {
      final position = await Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.high,
      );
      final latLng = LatLng(position.latitude, position.longitude);
      setState(() => _userLatLng = latLng);
      _mapController?.animateCamera(
        CameraUpdate.newLatLngZoom(latLng, 14.5),
      );
    } catch (_) {
      setState(() => _locationError = "Couldn't get current location.");
    }
  }

  Future<void> _searchNearby() async {
    if (_searchingNearby) return;
    setState(() => _searchingNearby = true);

    if (!_locationEnabled) {
      await _requestLocation();
    }

    try {
      final base = _userLatLng ?? _initialPosition.target;
      final results = await _fetchNearbyPlaces(base);

      setState(() {
        _places = results;
        _selectedPlace = null;
      });
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text("Places error: $e")),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _searchingNearby = false);
      }
    }
  }

  void _focusPlace(_NearbyPlace place) {
    setState(() => _selectedPlace = place);
    _mapController?.animateCamera(
      CameraUpdate.newLatLngZoom(place.position, 15.2),
    );
  }

  Future<List<_NearbyPlace>> _fetchNearbyPlaces(LatLng base) async {
    try {
      final data = await _placesChannel.invokeMethod<List<dynamic>>(
        "searchNearby",
        {
          "lat": base.latitude,
          "lng": base.longitude,
          "radius": 1500,
          "maxResults": 12,
          "types": ["restaurant"],
        },
      );

      if (data == null) return [];

      final results = <_NearbyPlace>[];
      for (final item in data) {
        final map = Map<String, dynamic>.from(item as Map);
        final latValue = map["lat"];
        final lngValue = map["lng"];
        if (latValue is! num || lngValue is! num) continue;

        final name = map["name"]?.toString() ?? "Restaurant";
        final subtitle = map["subtitle"]?.toString() ?? "";
        final photoUrl = map["photoUrl"]?.toString();

        String rating = "";
        final ratingValue = map["rating"];
        if (ratingValue is num) {
          rating = ratingValue.toStringAsFixed(1);
        } else if (ratingValue is String) {
          rating = ratingValue;
        }

        results.add(
          _NearbyPlace(
            id: map["id"]?.toString() ?? "${latValue}_$lngValue",
            name: name,
            subtitle: subtitle,
            rating: rating,
            photoUrl: photoUrl,
            position: LatLng(latValue.toDouble(), lngValue.toDouble()),
          ),
        );
      }

      return results;
    } on PlatformException catch (e) {
      throw Exception(e.message ?? e.code);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        GoogleMap(
          key: _mapKey,
          initialCameraPosition: _initialPosition,
          mapType: MapType.normal,
          buildingsEnabled: false,
          tiltGesturesEnabled: false,
          rotateGesturesEnabled: false,
          markers: _buildMarkers(),
          myLocationEnabled: _locationEnabled,
          myLocationButtonEnabled: _locationEnabled,
          zoomControlsEnabled: false,
          mapToolbarEnabled: false,
          compassEnabled: false,
          onMapCreated: (controller) {
            _mapController = controller;
            _mapController?.setMapStyle(_mapStyle);
            if (_userLatLng != null) {
              _mapController?.animateCamera(
                CameraUpdate.newLatLngZoom(_userLatLng!, 14.5),
              );
            }
            setState(() => _mapReady = true);
          },
        ),
        if (!_mapReady)
          const Center(
            child: CircularProgressIndicator(),
          ),
        if (_mapTimedOut)
          Align(
            alignment: Alignment.center,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: Colors.white.withOpacity(0.98),
                  borderRadius: BorderRadius.circular(16),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withOpacity(0.08),
                      blurRadius: 18,
                      offset: const Offset(0, 8),
                    ),
                  ],
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(
                      "Map didn't load",
                      style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      "Check API key restrictions, Maps SDK enabled, and emulator has Google Play.",
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Color(0xFF6B6B6B)),
                    ),
                    const SizedBox(height: 12),
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton(
                        onPressed: _retryMap,
                        child: const Text("Retry"),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
            child: Material(
              color: Colors.white.withOpacity(0.95),
              borderRadius: BorderRadius.circular(18),
              elevation: 4,
              shadowColor: Colors.black.withOpacity(0.08),
              child: TextField(
                controller: _searchController,
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                  hintText: "Search cuisines or places",
                  prefixIcon: const Icon(Icons.search, color: Color(0xFF8C8C8C)),
                  suffixIcon: IconButton(
                    icon: const Icon(Icons.tune, color: Color(0xFF8C8C8C)),
                    onPressed: () {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text("Filters coming soon")),
                      );
                    },
                  ),
                  border: InputBorder.none,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                ),
              ),
            ),
          ),
        ),
        Align(
          alignment: Alignment.bottomCenter,
          child: SafeArea(
            top: false,
            child: Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, _places.isNotEmpty ? 140 : 16),
              child: SizedBox(
                width: double.infinity,
                height: 48,
                child: ElevatedButton.icon(
                  onPressed: _searchingNearby ? null : _searchNearby,
                  icon: const Icon(Icons.near_me),
                  label: Text(_searchingNearby ? "Searching..." : "Search Nearby"),
                ),
              ),
            ),
          ),
        ),
        if (_places.isNotEmpty)
          DraggableScrollableSheet(
            minChildSize: 0.12,
            initialChildSize: 0.14,
            maxChildSize: 0.6,
            builder: (context, scrollController) {
              return Container(
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withOpacity(0.08),
                      blurRadius: 18,
                      offset: const Offset(0, -4),
                    ),
                  ],
                ),
                child: ListView(
                  controller: scrollController,
                  children: [
                    const SizedBox(height: 8),
                    Center(
                      child: Container(
                        width: 36,
                        height: 4,
                        decoration: BoxDecoration(
                          color: const Color(0xFFE0E0E0),
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 20),
                      child: Text(
                        "Nearby restaurants",
                        style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                      ),
                    ),
                    const SizedBox(height: 12),
                    SizedBox(
                      height: 240,
                      child: PageView.builder(
                        controller: _pageController,
                        itemCount: _places.length,
                        onPageChanged: (index) => _focusPlace(_places[index]),
                        itemBuilder: (context, index) {
                          return GestureDetector(
                            onTap: () => _focusPlace(_places[index]),
                            child: _PlaceCard(place: _places[index]),
                          );
                        },
                      ),
                    ),
                    const SizedBox(height: 16),
                  ],
                ),
              );
            },
          ),
        if (!_locationEnabled || _locationError != null)
          Align(
            alignment: Alignment.bottomLeft,
            child: SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 220),
                child: Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.white.withOpacity(0.96),
                    borderRadius: BorderRadius.circular(16),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withOpacity(0.08),
                        blurRadius: 18,
                        offset: const Offset(0, 8),
                      ),
                    ],
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.my_location, color: Color(0xFFFF8A5B)),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          _locationError ?? "Enable location to see nearby places.",
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                      const SizedBox(width: 8),
                      TextButton(
                        onPressed: _requestingLocation ? null : _requestLocation,
                        child: Text(_requestingLocation ? "..." : "Enable"),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _NearbyPlace {
  const _NearbyPlace({
    required this.id,
    required this.name,
    required this.subtitle,
    required this.rating,
    required this.photoUrl,
    required this.position,
  });

  final String id;
  final String name;
  final String subtitle;
  final String rating;
  final String? photoUrl;
  final LatLng position;
}

class _PlaceCard extends StatelessWidget {
  const _PlaceCard({required this.place});

  final _NearbyPlace place;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Material(
        color: Colors.white,
        elevation: 2,
        borderRadius: BorderRadius.circular(18),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                height: 130,
                width: double.infinity,
                child: place.photoUrl == null
                    ? Container(
                        color: const Color(0xFFF2F2F2),
                        alignment: Alignment.center,
                        child: const Icon(Icons.image, color: Color(0xFF9B9B9B)),
                      )
                    : Image.network(
                        place.photoUrl!,
                        fit: BoxFit.cover,
                        errorBuilder: (context, error, stackTrace) {
                          return Container(
                            color: const Color(0xFFF2F2F2),
                            alignment: Alignment.center,
                            child: const Icon(Icons.image, color: Color(0xFF9B9B9B)),
                          );
                        },
                      ),
              ),
              Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      place.name,
                      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      place.subtitle.isEmpty ? "Nearby" : place.subtitle,
                      style: const TextStyle(color: Color(0xFF6B6B6B)),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        const Icon(Icons.star, size: 16, color: Color(0xFFFFB74D)),
                        const SizedBox(width: 4),
                        Text(
                          place.rating.isEmpty ? "-" : place.rating,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        const Spacer(),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            color: const Color(0xFFF7F0E8),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: const Text(
                            "Open",
                            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class SavedTab extends StatelessWidget {
  const SavedTab({super.key});

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        const Text(
          "Saved places",
          style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 6),
        const Text(
          "Keep track of spots you want to try.",
          style: TextStyle(color: Color(0xFF6B6B6B)),
        ),
        const SizedBox(height: 16),
        _SavedCard(
          title: "Golden Spoon",
          subtitle: "Thai - 1.9 mi",
        ),
        const SizedBox(height: 12),
        _SavedCard(
          title: "Blue Harbor",
          subtitle: "Seafood - 2.4 mi",
        ),
      ],
    );
  }
}

class _SavedCard extends StatelessWidget {
  const _SavedCard({
    required this.title,
    required this.subtitle,
  });

  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.05),
            blurRadius: 16,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Row(
        children: [
          Container(
            width: 46,
            height: 46,
            decoration: BoxDecoration(
              color: const Color(0xFFEFF6FF),
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Icon(Icons.bookmark, color: Color(0xFF5B8CFF)),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
                const SizedBox(height: 4),
                Text(subtitle, style: const TextStyle(color: Color(0xFF6B6B6B))),
              ],
            ),
          ),
          const Icon(Icons.chevron_right),
        ],
      ),
    );
  }
}
