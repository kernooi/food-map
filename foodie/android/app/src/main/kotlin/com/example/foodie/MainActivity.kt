package com.example.foodie

import android.content.pm.PackageManager
import com.google.android.gms.maps.model.LatLng
import com.google.android.gms.tasks.Tasks
import com.google.android.libraries.places.api.Places
import com.google.android.libraries.places.api.model.CircularBounds
import com.google.android.libraries.places.api.model.Place
import com.google.android.libraries.places.api.net.FetchResolvedPhotoUriRequest
import com.google.android.libraries.places.api.net.FetchResolvedPhotoUriResponse
import com.google.android.libraries.places.api.net.PlacesClient
import com.google.android.libraries.places.api.net.SearchNearbyRequest
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
  private val channelName = "places_channel"

  override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
    super.configureFlutterEngine(flutterEngine)

    MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
      .setMethodCallHandler { call, result ->
        when (call.method) {
          "searchNearby" -> handleSearchNearby(call.arguments, result)
          else -> result.notImplemented()
        }
      }
  }

  private fun handleSearchNearby(arguments: Any?, result: MethodChannel.Result) {
    val args = arguments as? Map<*, *> ?: run {
      result.error("BAD_ARGS", "Missing arguments", null)
      return
    }

    val lat = (args["lat"] as? Number)?.toDouble()
    val lng = (args["lng"] as? Number)?.toDouble()
    if (lat == null || lng == null) {
      result.error("BAD_ARGS", "Missing lat/lng", null)
      return
    }

    val radius = (args["radius"] as? Number)?.toDouble() ?: 1500.0
    val maxResults = (args["maxResults"] as? Number)?.toInt() ?: 12
    val types = (args["types"] as? List<*>)
      ?.mapNotNull { it as? String }
      ?.ifEmpty { listOf("restaurant") }
      ?: listOf("restaurant")

    val placesClient = getPlacesClient()
    if (placesClient == null) {
      result.error("PLACES_INIT", "Missing Places API key", null)
      return
    }

    val placeFields = listOf(
      Place.Field.ID,
      Place.Field.DISPLAY_NAME,
      Place.Field.LOCATION,
      Place.Field.PRIMARY_TYPE_DISPLAY_NAME,
      Place.Field.FORMATTED_ADDRESS,
      Place.Field.USER_RATINGS_TOTAL,
      Place.Field.PRICE_LEVEL,
      Place.Field.RATING,
      Place.Field.PHONE_NUMBER,
      Place.Field.WEBSITE_URI,
      Place.Field.OPENING_HOURS,
      Place.Field.PHOTO_METADATAS,
    )

    val circle = CircularBounds.newInstance(LatLng(lat, lng), radius)
    val request = SearchNearbyRequest.builder(circle, placeFields)
      .setIncludedTypes(types)
      .setMaxResultCount(maxResults)
      .setRankPreference(SearchNearbyRequest.RankPreference.DISTANCE)
      .build()

    placesClient.searchNearby(request)
      .addOnSuccessListener { response ->
        val places = response.places
        val baseList = mutableListOf<MutableMap<String, Any?>>()
        val photoTasks = mutableListOf<com.google.android.gms.tasks.Task<FetchResolvedPhotoUriResponse>>()
        val photoIndices = mutableListOf<Int>()

        for (place in places) {
          val location = place.location
          val map = mutableMapOf<String, Any?>(
            "id" to place.id,
            "name" to place.displayName,
            "subtitle" to (place.primaryTypeDisplayName ?: place.formattedAddress ?: ""),
            "address" to place.formattedAddress,
            "rating" to place.rating,
            "ratingCount" to place.userRatingsTotal,
            "priceLevel" to place.priceLevel,
            "phone" to place.phoneNumber,
            "website" to place.websiteUri?.toString(),
            "openingHours" to place.openingHours?.weekdayText,
            "lat" to location?.latitude,
            "lng" to location?.longitude,
            "photoUrl" to null,
          )
          val placeIndex = baseList.size
          baseList.add(map)

          val photoMetadata = place.photoMetadatas?.firstOrNull()
          if (photoMetadata != null) {
            val photoRequest = FetchResolvedPhotoUriRequest.builder(photoMetadata)
              .setMaxWidth(800)
              .build()
            photoTasks.add(placesClient.fetchResolvedPhotoUri(photoRequest))
            photoIndices.add(placeIndex)
          }
        }

        if (photoTasks.isEmpty()) {
          result.success(baseList)
          return@addOnSuccessListener
        }

        Tasks.whenAllComplete(photoTasks)
          .addOnSuccessListener { tasks ->
            tasks.forEachIndexed { index, task ->
              val placeIndex = photoIndices[index]
              if (task.isSuccessful) {
                val responseTask = task.result as? FetchResolvedPhotoUriResponse
                val uri = responseTask?.uri
                if (uri != null) {
                  baseList[placeIndex]["photoUrl"] = uri.toString()
                }
              }
            }
            result.success(baseList)
          }
          .addOnFailureListener {
            result.success(baseList)
          }
      }
      .addOnFailureListener { e ->
        result.error("PLACES_ERROR", e.message, null)
      }
  }

  private fun getPlacesClient(): PlacesClient? {
    val apiKey = getApiKey() ?: return null
    if (!Places.isInitialized()) {
      Places.initializeWithNewPlacesApiEnabled(applicationContext, apiKey)
    }
    return Places.createClient(applicationContext)
  }

  private fun getApiKey(): String? {
    return try {
      val appInfo =
        packageManager.getApplicationInfo(packageName, PackageManager.GET_META_DATA)
      appInfo.metaData?.getString("com.google.android.geo.API_KEY")
    } catch (_: Exception) {
      null
    }
  }
}
