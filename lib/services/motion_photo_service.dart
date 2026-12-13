import 'dart:convert';
import 'dart:typed_data';

import '../models/livepack_model.dart';

class MotionPhotoService {
  static Future<Uint8List> buildMotionPhotoJpg(UnpackedLivePhoto photo) async {
    final imageBytes = await photo.coverImage.readAsBytes();
    final videoBytes = await photo.motionVideo.readAsBytes();
    final videoLength = videoBytes.length;

    final xmpPayload = '<x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="Adobe XMP Core 5.1.0-jc003">'
        '<rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">'
        '<rdf:Description rdf:about="" '
        'xmlns:GCamera="http://ns.google.com/photos/1.0/camera/" '
        'xmlns:Container="http://ns.google.com/photos/1.0/container/" '
        'xmlns:Item="http://ns.google.com/photos/1.0/container/item/" '
        'GCamera:MotionPhoto="1" '
        'GCamera:MotionPhotoVersion="1" '
        'GCamera:MotionPhotoPresentationTimestampUs="0">'
        '<Container:Directory>'
        '<rdf:Seq>'
        '<rdf:li rdf:parseType="Resource">'
        '<Container:Item Item:Mime="image/jpeg" Item:Semantic="Primary" Item:Length="0" Item:Padding="0"/>'
        '</rdf:li>'
        '<rdf:li rdf:parseType="Resource">'
        '<Container:Item Item:Mime="video/mp4" Item:Semantic="MotionPhoto" Item:Length="$videoLength" Item:Padding="0"/>'
        '</rdf:li>'
        '</rdf:Seq>'
        '</Container:Directory>'
        '</rdf:Description>'
        '</rdf:RDF>'
        '</x:xmpmeta>';

    final xmpHeader = utf8.encode('http://ns.adobe.com/xap/1.0/\x00');
    final xmpData = utf8.encode(xmpPayload);
    final totalApp1Length = 2 + xmpHeader.length + xmpData.length;

    final app1Marker = BytesBuilder();
    app1Marker.add([0xFF, 0xE1]);
    app1Marker.add([(totalApp1Length >> 8) & 0xFF, totalApp1Length & 0xFF]);
    app1Marker.add(xmpHeader);
    app1Marker.add(xmpData);

    final finalBuilder = BytesBuilder(copy: false);
    if (imageBytes.length >= 2 && imageBytes[0] == 0xFF && imageBytes[1] == 0xD8) {
      finalBuilder.add([0xFF, 0xD8]);
      finalBuilder.add(app1Marker.takeBytes());
      finalBuilder.add(imageBytes.sublist(2));
    } else {
      finalBuilder.add(imageBytes);
    }
    finalBuilder.add(videoBytes);
    return finalBuilder.takeBytes();
  }
}