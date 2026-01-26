import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:geolocator/geolocator.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dashboard.dart';
import 'login_page.dart';
import 'profile_tab.dart';

class MainShell extends StatefulWidget {
  const MainShell({super.key});

  @override
  State<MainShell> createState() => _MainShellState();
}

class SavedPlacesController extends ValueNotifier<List<_NearbyPlace>> {
  SavedPlacesController() : super(<_NearbyPlace>[]) {
    _authSub = _auth.authStateChanges().listen((user) {
      _uid = user?.uid;
      if (_uid == null) {
        value = <_NearbyPlace>[];
      } else {
        _loadForUser(_uid!);
      }
    });
  }

  final FirebaseAuth _auth = FirebaseAuth.instance;
  StreamSubscription<User?>? _authSub;
  String? _uid;

  bool get isSignedIn => _uid != null;

  bool contains(_NearbyPlace place) {
    return value.any((item) => item.id == place.id);
  }

  void addPlace(_NearbyPlace place) {
    if (!isSignedIn) return;
    if (contains(place)) return;
    value = [...value, place];
    _persist();
  }

  void removePlace(_NearbyPlace place) {
    if (!isSignedIn) return;
    value = value.where((item) => item.id != place.id).toList();
    _persist();
  }

  void togglePlace(_NearbyPlace place) {
    if (!isSignedIn) return;
    if (contains(place)) {
      removePlace(place);
    } else {
      addPlace(place);
    }
  }

  @override
  void dispose() {
    _authSub?.cancel();
    super.dispose();
  }

  String _keyForUser(String uid) => "saved_places_$uid";

  Future<void> _loadForUser(String uid) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_keyForUser(uid));
    if (raw == null || raw.isEmpty) {
      value = <_NearbyPlace>[];
      return;
    }

    try {
      final decoded = jsonDecode(raw) as List<dynamic>;
      final places = decoded
          .map((item) => _NearbyPlace.fromJson(Map<String, dynamic>.from(item as Map)))
          .toList();
      value = places;
    } catch (_) {
      value = <_NearbyPlace>[];
    }
  }

  Future<void> _persist() async {
    if (_uid == null) return;
    final prefs = await SharedPreferences.getInstance();
    final payload = value.map((place) => place.toJson()).toList();
    await prefs.setString(_keyForUser(_uid!), jsonEncode(payload));
  }
}

class _MainShellState extends State<MainShell> {
  int _index = 0;
  final SavedPlacesController _savedPlaces = SavedPlacesController();

  @override
  void dispose() {
    _savedPlaces.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const titles = ["Map", "Discover", "Saved", "Profile"];
    final tabs = [
      MapTab(savedPlaces: _savedPlaces),
      const Dashboard(embedded: true),
      SavedTab(savedPlaces: _savedPlaces),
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
  const MapTab({super.key, required this.savedPlaces});

  final SavedPlacesController savedPlaces;

  @override
  State<MapTab> createState() => _MapTabState();
}

class _MapTabState extends State<MapTab> {
  static const _initialPosition = CameraPosition(
    target: LatLng(3.1390, 101.6869),
    zoom: 13.5,
  );

  static const MethodChannel _placesChannel = MethodChannel('places_channel');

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

  final _searchController = TextEditingController();
  final _pageController = PageController(viewportFraction: 0.82);
  bool _mapReady = false;
  bool _mapTimedOut = false;
  Timer? _timeoutTimer;
  Key _mapKey = UniqueKey();
  GoogleMapController? _mapController;
  bool _locationEnabled = false;
  bool _requestingLocation = false;
  bool _searchingNearby = false;
  bool _showCards = false;
  String? _locationError;
  LatLng? _userLatLng;
  LatLng? _locationMarker;
  List<_NearbyPlace> _places = [];
  _NearbyPlace? _selectedPlace;
  double _cardDragOffset = 0;

  bool get _cardsVisible => _showCards && _places.isNotEmpty;
  double get _cardStackHeight => 280;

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
    if (_selectedPlace != null) {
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

    if (_locationMarker == null) return <Marker>{};

    return {
      Marker(
        markerId: const MarkerId("selected_location"),
        position: _locationMarker!,
        icon: BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueAzure),
      ),
    };
  }

  Future<void> _requestLocation({bool setMarker = false}) async {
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
    await _updateUserLocation(setMarker: setMarker);
  }

  Future<void> _updateUserLocation({bool setMarker = false}) async {
    try {
      final position = await Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.high,
      );
      final latLng = LatLng(position.latitude, position.longitude);
      if (!mounted) return;
      setState(() {
        _userLatLng = latLng;
        if (setMarker || _locationMarker == null) {
          _locationMarker = latLng;
          if (setMarker) {
            _selectedPlace = null;
          }
        }
      });
      _mapController?.animateCamera(
        CameraUpdate.newLatLngZoom(latLng, 14.5),
      );
    } catch (_) {
      if (mounted) {
        setState(() => _locationError = "Couldn't get current location.");
      }
    }
  }

  Future<void> _searchNearby() async {
    if (_searchingNearby) return;
    setState(() => _searchingNearby = true);

    if (!_locationEnabled) {
      await _requestLocation();
    }

    try {
      final base = _locationMarker ?? _userLatLng ?? _initialPosition.target;
      final results = await _fetchNearbyPlaces(base);
      setState(() {
        _places = results;
        _showCards = results.isNotEmpty;
        _selectedPlace = null;
      });

      if (results.isEmpty && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("No nearby restaurants found.")),
        );
      }

      if (results.isNotEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          if (_pageController.hasClients) {
            _pageController.jumpToPage(0);
          }
        });
      }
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

  void _handleMapTap(LatLng position) {
    setState(() {
      _locationMarker = position;
      _selectedPlace = null;
    });
  }

  Future<void> _returnToCurrentLocation() async {
    if (_requestingLocation) return;

    if (!_locationEnabled) {
      await _requestLocation(setMarker: true);
      return;
    }

    await _updateUserLocation(setMarker: true);
  }

  void _focusPlace(_NearbyPlace place) {
    setState(() => _selectedPlace = place);
    _mapController?.animateCamera(
      CameraUpdate.newLatLngZoom(place.position, 15.2),
    );
  }

  String _heroTag(_NearbyPlace place) => "place_${place.id}";

  void _showPlaceDetails(_NearbyPlace place) {
    showGeneralDialog(
      context: context,
      barrierDismissible: true,
      barrierLabel: "Place details",
      barrierColor: Colors.black.withOpacity(0.25),
      transitionDuration: const Duration(milliseconds: 240),
      pageBuilder: (context, animation, secondaryAnimation) {
        return Center(
          child: _PlaceDetailsCard(
            place: place,
            heroTag: _heroTag(place),
            savedPlaces: widget.savedPlaces,
          ),
        );
      },
      transitionBuilder: (context, animation, secondaryAnimation, child) {
        final curve = CurvedAnimation(parent: animation, curve: Curves.easeOutCubic);
        return FadeTransition(
          opacity: curve,
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.9, end: 1.0).animate(curve),
            child: child,
          ),
        );
      },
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
        final address = map["address"]?.toString() ?? "";
        final photoUrl = map["photoUrl"]?.toString();
        final website = map["website"]?.toString();
        final phone = map["phone"]?.toString();
        final openingHours = (map["openingHours"] as List?)
                ?.map((e) => e.toString())
                .toList() ??
            <String>[];

        int? priceLevel;
        final priceValue = map["priceLevel"];
        if (priceValue is num) {
          priceLevel = priceValue.toInt();
        }

        int? ratingCount;
        final ratingCountValue = map["ratingCount"];
        if (ratingCountValue is num) {
          ratingCount = ratingCountValue.toInt();
        }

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
            address: address,
            rating: rating,
            ratingCount: ratingCount,
            priceLevel: priceLevel,
            photoUrl: photoUrl,
            website: website,
            phone: phone,
            openingHours: openingHours,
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
    final cardInset = _cardsVisible ? _cardStackHeight + 10 : 16.0;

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
          onTap: _handleMapTap,
          myLocationEnabled: _locationEnabled,
          myLocationButtonEnabled: false,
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
              padding: EdgeInsets.fromLTRB(16, 0, 16, cardInset),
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
        Align(
          alignment: Alignment.bottomRight,
          child: SafeArea(
            top: false,
            child: Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, cardInset + 64),
              child: Material(
                color: Colors.white.withOpacity(0.96),
                elevation: 4,
                shadowColor: Colors.black.withOpacity(0.12),
                shape: const CircleBorder(),
                child: IconButton(
                  icon: const Icon(Icons.my_location),
                  color: const Color(0xFFFF8A5B),
                  tooltip: "Back to current location",
                  onPressed: _requestingLocation ? null : _returnToCurrentLocation,
                ),
              ),
            ),
          ),
        ),
        Align(
          alignment: Alignment.bottomCenter,
          child: SafeArea(
            top: false,
            child: IgnorePointer(
              ignoring: !_cardsVisible,
              child: AnimatedSlide(
                offset: _cardsVisible ? Offset.zero : const Offset(0, 0.6),
                duration: const Duration(milliseconds: 260),
                curve: Curves.easeOutCubic,
                child: AnimatedOpacity(
                  opacity: _cardsVisible ? 1 : 0,
                  duration: const Duration(milliseconds: 220),
                  child: SizedBox(
                    height: _cardStackHeight,
                    child: Transform.translate(
                      offset: Offset(0, _cardDragOffset),
                      child: GestureDetector(
                        onVerticalDragUpdate: (details) {
                          if (!_cardsVisible) return;
                          setState(() {
                            _cardDragOffset =
                                (_cardDragOffset + details.delta.dy).clamp(0, 120);
                          });
                        },
                        onVerticalDragEnd: (details) {
                          if (_cardDragOffset > 70) {
                            setState(() {
                              _showCards = false;
                              _cardDragOffset = 0;
                            });
                            return;
                          }
                          setState(() => _cardDragOffset = 0);
                        },
                        child: _PlaceCardStack(
                          places: _places,
                          controller: _pageController,
                          heroTagBuilder: _heroTag,
                          onPageChanged: (index) => _focusPlace(_places[index]),
                          onCardTap: (place) {
                            _focusPlace(place);
                            _showPlaceDetails(place);
                          },
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        if (!_locationEnabled || _locationError != null)
          Align(
            alignment: Alignment.bottomLeft,
            child: SafeArea(
              top: false,
              child: Padding(
                padding: EdgeInsets.fromLTRB(16, 0, 16, cardInset + 90),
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

class _PlaceCardStack extends StatelessWidget {
  const _PlaceCardStack({
    required this.places,
    required this.controller,
    required this.heroTagBuilder,
    required this.onPageChanged,
    required this.onCardTap,
  });

  final List<_NearbyPlace> places;
  final PageController controller;
  final String Function(_NearbyPlace) heroTagBuilder;
  final ValueChanged<int> onPageChanged;
  final ValueChanged<_NearbyPlace> onCardTap;

  @override
  Widget build(BuildContext context) {
    if (places.isEmpty) {
      return const SizedBox.shrink();
    }

    return Stack(
      alignment: Alignment.center,
      children: [
        Positioned(
          bottom: 18,
          child: Transform.rotate(
            angle: -0.08,
            child: Container(
              width: 260,
              height: 160,
              decoration: BoxDecoration(
                color: const Color(0xFFF7F0E8),
                borderRadius: BorderRadius.circular(22),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withOpacity(0.08),
                    blurRadius: 16,
                    offset: const Offset(0, 10),
                  ),
                ],
              ),
            ),
          ),
        ),
        Positioned(
          bottom: 10,
          child: Transform.rotate(
            angle: 0.06,
            child: Container(
              width: 270,
              height: 170,
              decoration: BoxDecoration(
                color: const Color(0xFFFFFBF6),
                borderRadius: BorderRadius.circular(22),
                border: Border.all(color: const Color(0xFFFFE6D7)),
              ),
            ),
          ),
        ),
        PageView.builder(
          controller: controller,
          itemCount: places.length,
          onPageChanged: onPageChanged,
          itemBuilder: (context, index) {
            final place = places[index];
            return AnimatedBuilder(
              animation: controller,
              builder: (context, child) {
                final hasPositions = controller.positions.isNotEmpty;
                final page = hasPositions
                    ? (controller.page ?? controller.initialPage.toDouble())
                    : controller.initialPage.toDouble();
                final diff = (page - index).abs();
                final scale = (1 - diff * 0.12).clamp(0.86, 1.0);
                final translate = (1 - scale) * 26;
                final tilt = (page - index) * 0.03;
                return Transform.translate(
                  offset: Offset(0, translate),
                  child: Transform.rotate(
                    angle: tilt,
                    child: Transform.scale(
                      scale: scale,
                      child: child,
                    ),
                  ),
                );
              },
              child: GestureDetector(
                onTap: () => onCardTap(place),
                child: Hero(
                  tag: heroTagBuilder(place),
                  child: _PlaceCard(place: place),
                ),
              ),
            );
          },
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
    required this.address,
    required this.rating,
    required this.ratingCount,
    required this.priceLevel,
    required this.photoUrl,
    required this.website,
    required this.phone,
    required this.openingHours,
    required this.position,
  });

  final String id;
  final String name;
  final String subtitle;
  final String address;
  final String rating;
  final int? ratingCount;
  final int? priceLevel;
  final String? photoUrl;
  final String? website;
  final String? phone;
  final List<String> openingHours;
  final LatLng position;

  Map<String, dynamic> toJson() {
    return {
      "id": id,
      "name": name,
      "subtitle": subtitle,
      "address": address,
      "rating": rating,
      "ratingCount": ratingCount,
      "priceLevel": priceLevel,
      "photoUrl": photoUrl,
      "website": website,
      "phone": phone,
      "openingHours": openingHours,
      "lat": position.latitude,
      "lng": position.longitude,
    };
  }

  static _NearbyPlace fromJson(Map<String, dynamic> json) {
    final lat = (json["lat"] as num?)?.toDouble() ?? 0;
    final lng = (json["lng"] as num?)?.toDouble() ?? 0;
    final opening = (json["openingHours"] as List?)
            ?.map((e) => e.toString())
            .toList() ??
        <String>[];

    int? ratingCount;
    final ratingCountValue = json["ratingCount"];
    if (ratingCountValue is num) {
      ratingCount = ratingCountValue.toInt();
    }

    int? priceLevel;
    final priceValue = json["priceLevel"];
    if (priceValue is num) {
      priceLevel = priceValue.toInt();
    }

    return _NearbyPlace(
      id: json["id"]?.toString() ?? "${lat}_$lng",
      name: json["name"]?.toString() ?? "Restaurant",
      subtitle: json["subtitle"]?.toString() ?? "",
      address: json["address"]?.toString() ?? "",
      rating: json["rating"]?.toString() ?? "",
      ratingCount: ratingCount,
      priceLevel: priceLevel,
      photoUrl: json["photoUrl"]?.toString(),
      website: json["website"]?.toString(),
      phone: json["phone"]?.toString(),
      openingHours: opening,
      position: LatLng(lat, lng),
    );
  }
}

class _PlaceCard extends StatelessWidget {
  const _PlaceCard({required this.place});

  final _NearbyPlace place;

  String _priceText() {
    if (place.priceLevel == null || place.priceLevel == 0) return "Price n/a";
    return "\$" * place.priceLevel!.clamp(1, 4);
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: Material(
        color: Colors.white,
        elevation: 5,
        shadowColor: Colors.black.withOpacity(0.12),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: const BorderSide(color: Color(0xFFFFE5D6)),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(22),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                height: 140,
                width: double.infinity,
                child: place.photoUrl == null
                    ? Container(
                        color: const Color(0xFFF2F2F2),
                        alignment: Alignment.center,
                        child: const Icon(Icons.image, color: Color(0xFF9B9B9B)),
                      )
                    : Stack(
                        fit: StackFit.expand,
                        children: [
                          Image.network(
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
                          Positioned(
                            left: 12,
                            top: 12,
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                              decoration: BoxDecoration(
                                color: Colors.white.withOpacity(0.9),
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: Text(
                                place.subtitle.isEmpty ? "Restaurant" : place.subtitle,
                                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                              ),
                            ),
                          ),
                        ],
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
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      place.address.isEmpty ? "Nearby" : place.address,
                      style: const TextStyle(color: Color(0xFF6B6B6B), fontSize: 12),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        const Icon(Icons.star, size: 16, color: Color(0xFFFFB74D)),
                        const SizedBox(width: 4),
                        Text(
                          place.rating.isEmpty ? "-" : place.rating,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        if (place.ratingCount != null) ...[
                          const SizedBox(width: 6),
                          Text(
                            "(${place.ratingCount})",
                            style: const TextStyle(color: Color(0xFF6B6B6B), fontSize: 12),
                          ),
                        ],
                        const Spacer(),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            color: const Color(0xFFF7F0E8),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(
                            _priceText(),
                            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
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

class _PlaceDetailsCard extends StatelessWidget {
  const _PlaceDetailsCard({
    required this.place,
    required this.heroTag,
    required this.savedPlaces,
  });

  final _NearbyPlace place;
  final String heroTag;
  final SavedPlacesController savedPlaces;

  String _priceText() {
    if (place.priceLevel == null || place.priceLevel == 0) return "Price not available";
    return "Price: ${"\$" * place.priceLevel!.clamp(1, 4)}";
  }

  void _showAuthPrompt(BuildContext context) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text("Sign in required"),
        content: const Text("Please sign in to save places to your account."),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text("Cancel"),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.of(context).pop();
              Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const LoginPage()),
              );
            },
            child: const Text("Sign in"),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: Hero(
          tag: heroTag,
          child: Container(
            margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(24),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withOpacity(0.18),
                  blurRadius: 24,
                  offset: const Offset(0, 12),
                ),
              ],
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(24),
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            place.name,
                            style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.close),
                          onPressed: () => Navigator.of(context).pop(),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(18),
                      child: SizedBox(
                        height: 200,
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
                    ),
                    const SizedBox(height: 16),
                    if (place.address.isNotEmpty)
                      Row(
                        children: [
                          const Icon(Icons.place, color: Color(0xFFFF8A5B)),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              place.address,
                              style: const TextStyle(color: Color(0xFF6B6B6B)),
                            ),
                          ),
                        ],
                      ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        const Icon(Icons.star, size: 18, color: Color(0xFFFFB74D)),
                        const SizedBox(width: 6),
                        Text(
                          place.rating.isEmpty ? "No rating yet" : place.rating,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        if (place.ratingCount != null) ...[
                          const SizedBox(width: 6),
                          Text(
                            "(${place.ratingCount})",
                            style: const TextStyle(color: Color(0xFF6B6B6B), fontSize: 12),
                          ),
                        ],
                        const Spacer(),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          decoration: BoxDecoration(
                            color: const Color(0xFFF7F0E8),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(
                            _priceText(),
                            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      "Hours",
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 6),
                    if (place.openingHours.isEmpty)
                      const Text(
                        "Hours not available",
                        style: TextStyle(color: Color(0xFF6B6B6B)),
                      )
                    else
                      Text(
                        place.openingHours.join("\n"),
                        style: const TextStyle(color: Color(0xFF6B6B6B)),
                      ),
                    const SizedBox(height: 16),
                    const Text(
                      "Menu",
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      place.website?.isNotEmpty == true
                          ? "Menu available on website"
                          : "Menu not available yet",
                      style: const TextStyle(color: Color(0xFF6B6B6B)),
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      "Contact",
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      place.phone?.isNotEmpty == true
                          ? place.phone!
                          : "Phone not available",
                      style: const TextStyle(color: Color(0xFF6B6B6B)),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      place.website?.isNotEmpty == true
                          ? place.website!
                          : "Website not available",
                      style: const TextStyle(color: Color(0xFF6B6B6B)),
                    ),
                    const SizedBox(height: 18),
                    ValueListenableBuilder<List<_NearbyPlace>>(
                      valueListenable: savedPlaces,
                      builder: (context, saved, _) {
                        final isSaved = savedPlaces.contains(place);
                        return Row(
                          children: [
                            Expanded(
                              child: ElevatedButton.icon(
                                onPressed: () {},
                                icon: const Icon(Icons.directions),
                                label: const Text("Directions"),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: OutlinedButton.icon(
                                onPressed: () {
                                  if (!savedPlaces.isSignedIn) {
                                    _showAuthPrompt(context);
                                    return;
                                  }
                                  savedPlaces.togglePlace(place);
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text(
                                        isSaved ? "Removed from saved" : "Saved place",
                                      ),
                                    ),
                                  );
                                },
                                icon: Icon(
                                  isSaved ? Icons.bookmark : Icons.bookmark_border,
                                ),
                                label: Text(isSaved ? "Saved" : "Save"),
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class SavedTab extends StatelessWidget {
  const SavedTab({super.key, required this.savedPlaces});

  final SavedPlacesController savedPlaces;

  void _showPlaceDetails(BuildContext context, _NearbyPlace place) {
    showGeneralDialog(
      context: context,
      barrierDismissible: true,
      barrierLabel: "Place details",
      barrierColor: Colors.black.withOpacity(0.25),
      transitionDuration: const Duration(milliseconds: 240),
      pageBuilder: (context, animation, secondaryAnimation) {
        return Center(
          child: _PlaceDetailsCard(
            place: place,
            heroTag: "place_${place.id}",
            savedPlaces: savedPlaces,
          ),
        );
      },
      transitionBuilder: (context, animation, secondaryAnimation, child) {
        final curve = CurvedAnimation(parent: animation, curve: Curves.easeOutCubic);
        return FadeTransition(
          opacity: curve,
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.9, end: 1.0).animate(curve),
            child: child,
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<List<_NearbyPlace>>(
      valueListenable: savedPlaces,
      builder: (context, saved, _) {
        if (!savedPlaces.isSignedIn) {
          return ListView(
            padding: const EdgeInsets.all(20),
            children: [
              const Text(
                "Saved places",
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 6),
              const Text(
                "Sign in to save and sync your favorite spots.",
                style: TextStyle(color: Color(0xFF6B6B6B)),
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                height: 46,
                child: ElevatedButton(
                  onPressed: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const LoginPage()),
                    );
                  },
                  child: const Text("Sign in or sign up"),
                ),
              ),
            ],
          );
        }

        if (saved.isEmpty) {
          return ListView(
            padding: const EdgeInsets.all(20),
            children: const [
              Text(
                "Saved places",
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
              ),
              SizedBox(height: 6),
              Text(
                "No saved places yet. Tap Save on a place to keep it here.",
                style: TextStyle(color: Color(0xFF6B6B6B)),
              ),
            ],
          );
        }

        return ListView.separated(
          padding: const EdgeInsets.all(20),
          itemCount: saved.length + 1,
          separatorBuilder: (_, __) => const SizedBox(height: 12),
          itemBuilder: (context, index) {
            if (index == 0) {
              return const Text(
                "Saved places",
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
              );
            }

            final place = saved[index - 1];
            return Hero(
              tag: "place_${place.id}",
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  borderRadius: BorderRadius.circular(16),
                  onTap: () => _showPlaceDetails(context, place),
                  child: _SavedPlaceCard(place: place),
                ),
              ),
            );
          },
        );
      },
    );
  }
}

class _SavedPlaceCard extends StatelessWidget {
  const _SavedPlaceCard({required this.place});

  final _NearbyPlace place;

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
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: SizedBox(
              width: 52,
              height: 52,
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
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(place.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                const SizedBox(height: 4),
                Text(
                  place.address.isEmpty ? place.subtitle : place.address,
                  style: const TextStyle(color: Color(0xFF6B6B6B)),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          const Icon(Icons.chevron_right),
        ],
      ),
    );
  }
}
