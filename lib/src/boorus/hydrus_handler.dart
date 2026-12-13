import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';

import 'package:lolisnatcher/gen/strings.g.dart';
import 'package:lolisnatcher/src/data/booru_item.dart';
import 'package:lolisnatcher/src/data/tag.dart';
import 'package:lolisnatcher/src/handlers/booru_handler.dart';
import 'package:lolisnatcher/src/handlers/navigation_handler.dart';
import 'package:lolisnatcher/src/utils/dio_network.dart';
import 'package:lolisnatcher/src/utils/logger.dart';
import 'package:lolisnatcher/src/widgets/common/flash_elements.dart';
import 'package:dio/dio.dart';
import 'package:lolisnatcher/src/data/tag_suggestion.dart';

import 'dart:math';

import 'package:lolisnatcher/src/handlers/settings_handler.dart';

// TODO refactor

class HydrusHandler extends BooruHandler {
  HydrusHandler(super.booru, super.limit);
  @override
  bool get hasSizeData => true;

  dynamic _fileIDs;

  @override
  bool get hasTagSuggestions => true;

  @override
  Map<String, String> getHeaders() {
    return {
      ...super.getHeaders(),
      'Hydrus-Client-API-Access-Key': booru.apiKey!,
    };
  }

  @override
  Future<List> parseListFromResponse(dynamic response) async {
    final Map<String, dynamic> parsedResponse = response.data is String ? jsonDecode(response.data) : response.data;
    if (parsedResponse['file_ids'] != null) {
      _fileIDs = parsedResponse['file_ids'];
      return await getResultsPage(pageNum);
    } else {
      return [];
    }
  }

  Future<bool> verifyApiAccess() async {
    Logger.Inst().log('Verifying access', 'HydrusHandler', 'verifyApiAccess', LogTypes.booruHandlerInfo);
    try {
      final response = await DioNetwork.head('${booru.baseURL}/verify_access_key', headers: getHeaders());
      if (response.statusCode == 200) {
        return true;
      }
    } catch (e) {
      Logger.Inst().log(e.toString(), 'HydrusHandler', 'verifyApiAccess', LogTypes.exception);
    }
    return false;
  }

  @override
  Future search(String tags, int? pageNumCustom, {bool withCaptchaCheck = true}) async {
    if (prevTags != tags) {
      fetched.value = [];
      prevTags = tags;
    }

    final String url = makeURL(tags);
    Logger.Inst().log(url, 'HydrusHandler', 'Search', LogTypes.booruHandlerSearchURL);

    if (_fileIDs == null) {
      try {
        final response = await DioNetwork.get(url, headers: getHeaders());
        if (response.statusCode == 200) {
          final Map<String, dynamic> parsedResponse = response.data is String
              ? jsonDecode(response.data)
              : response.data;
          if (parsedResponse['file_ids'] != null) {
            _fileIDs = parsedResponse['file_ids'];
            return await getResultsPage(pageNum);
          }
          prevTags = tags;
          return fetched;
        }
      } catch (e, s) {
        Logger.Inst().log(
          e.toString(),
          'HydrusHandler',
          'Search',
          LogTypes.exception,
          s: s,
        );
        return fetched;
      }
    } else {
      return getResultsPage(pageNum);
    }
  }

  Future getResultsPage(int pageNum) async {
    limit = limit > 20 ? 20 : limit;

    try {
      final int pageMax = (_fileIDs.length > limit ? (_fileIDs.length / limit).ceil() : 1);
      if (pageNum >= pageMax) {
        locked = true;
      } else {
        final int lowerBound = ((pageNum < 1) ? 0 : pageNum * limit);
        final int upperBound = (pageNum + 1 < pageMax) ? (lowerBound + limit) : _fileIDs.length;
        String fileIDString = '[';
        for (int i = lowerBound; i < upperBound; i++) {
          fileIDString += _fileIDs[i].toString();
          if (i != upperBound - 1) {
            fileIDString += ',';
          }
        }
        fileIDString += ']';
        final String url = '${booru.baseURL}/get_files/file_metadata?file_ids=$fileIDString';
        final response = await DioNetwork.get(
          url,
          headers: {
            ...super.getHeaders(),
            if (booru.apiKey?.isNotEmpty == true) 'Hydrus-Client-API-Access-Key': booru.apiKey,
          },
        );
        if (response.statusCode == 200) {
          final parsedResponse = response.data;
          //Logger.Inst().log(response.data, "HydrusHandler", "getResultsPage", LogTypes.booruHandlerRawFetched);

          final List<BooruItem> newItems = [];
          for (int i = 0; i < parsedResponse['metadata'].length; i++) {
            final List<String> tagList = [];
            List responseTags = [];

            final Map<String, dynamic>? tagsMap = parsedResponse['metadata'][i]['tags'];
            if (tagsMap != null) {
              for (final MapEntry entry in tagsMap.entries) {
                if (entry.value['name'] == 'all known tags') {
                  responseTags = entry.value['display_tags']['0'] ?? [];
                }
              }
            }

            for (int x = 0; x < responseTags.length; x++) {
              tagList.add(responseTags[x].toString());
            }
            if (parsedResponse['metadata'][i]['file_id'] != null) {
              final List dynKnownUrls = parsedResponse['metadata'][i]['known_urls'];
              final List<String> knownUrls = [];
              if (dynKnownUrls.isNotEmpty) {
                for (final element in dynKnownUrls) {
                  knownUrls.add(element.toString());
                }
              }

              final Map<String, dynamic> meta = parsedResponse['metadata'][i];
              final String query = 'file_id=${meta['file_id']}&Hydrus-Client-API-Access-Key=${booru.apiKey}';
              final String mime = meta['mime'] ?? '';
              final int width = meta['width'] ?? 0;
              final int height = meta['height'] ?? 0;
              final bool isImage = mime.startsWith('image/');
              final bool canRender =
                  isImage && mime != 'image/gif' && meta['duration'] == null && width > 0 && height > 0;

              final String fileUrl = '${booru.baseURL}/get_files/file?$query';
              String thumbUrl = '${booru.baseURL}/get_files/thumbnail?$query';
              String sampleUrl = isImage ? fileUrl : thumbUrl;

              if (canRender) {
                final String renderUrl = '${booru.baseURL}/get_files/render?$query&render_format=33&render_quality=85';
                final double scale = min(1, 600 / max(width, height));
                thumbUrl =
                    '$renderUrl&width=${max(1, (width * scale).round())}&height=${max(1, (height * scale).round())}';
                sampleUrl = renderUrl;
              }

              final bool isAnimated = isImage && (mime == 'image/gif' || meta['duration'] != null);
              if (isAnimated && SettingsHandler.instance.gifsAsThumbnails) {
                thumbUrl = fileUrl;
              }

              final BooruItem item = BooruItem(
                fileURL: fileUrl,
                sampleURL: sampleUrl,
                thumbnailURL: thumbUrl,
                tagsList: tagList.map(Tag.new).toList(),
                postURL:
                    "${booru.baseURL}/get_files/file_metadata?file_ids=[${parsedResponse['metadata'][i]['file_id']}]&Hydrus-Client-API-Access-Key=${booru.apiKey}",
                fileExt: parsedResponse['metadata'][i]['ext'].toString().substring(1),
                fileWidth: meta['width']?.toDouble(),
                fileHeight: meta['height']?.toDouble(),
                md5String: parsedResponse['metadata'][i]['hash'],
                sources: knownUrls,
                fileNameExtras: 'Hydrus_',
              );

              newItems.add(item);
            }
          }

          await afterParseResponse(newItems);
          return fetched;
        } else {
          Logger.Inst().log('Getting metadata failed', 'HydrusHandler', 'getResultsPage', LogTypes.booruHandlerInfo);
        }
      }
    } catch (e, s) {
      Logger.Inst().log(
        e.toString(),
        'HydrusHandler',
        'getResultsPage',
        LogTypes.exception,
        s: s,
      );
    }
    return fetched;
  }

  Future addURL(BooruItem item, {bool usePostUrl = false}) async {
    try {
      String? derivedSource;
      try {
        final uri = Uri.parse(usePostUrl ? item.postURL : item.fileURL);
        derivedSource = uri.host.replaceFirst('www.', '');
      } catch (_) {}
      final String url = '${booru.baseURL}/add_urls/add_url';
      Logger.Inst().log(url, 'HydrusHandler', 'addURL', LogTypes.booruHandlerInfo);
      Logger.Inst().log(booru.apiKey, 'HydrusHandler', 'addURL', LogTypes.booruHandlerInfo);
      // Uses dio because darts http post doesn't send the content type header correctly and the post doesn't work
      final List<String> tags = [];
      String tagString = '';
      for (final element in item.tagsList) {
        tags.add(element.fullString.replaceAll('_', ' '));
        tagString += '"$element",';
      }
      tagString = tagString.substring(0, tagString.length - 1);
      await DioNetwork.post(
        url,
        headers: {
          HttpHeaders.contentTypeHeader: 'application/json',
          if (booru.apiKey?.isNotEmpty == true) 'Hydrus-Client-API-Access-Key': booru.apiKey,
        },
        data: {
          'url': usePostUrl ? item.postURL : item.fileURL,
          'filterable_tags': item.tagsList.map((t) => t.fullString).toList(),
          'service_keys_to_additional_tags': {
            '6c6f63616c2074616773': [
              'unchecked',
              if (derivedSource != null) 'site:$derivedSource',
            ],
          },
        },
      );
    } catch (e, s) {
      final context = NavigationHandler.instance.navContext;
      FlashElements.showSnackbar(
        duration: null,
        title: Text(
          context.loc.errorExclamation,
          style: const TextStyle(fontSize: 20),
        ),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(context.loc.hydrus.importError),
            Text(context.loc.hydrus.apiPermissionsRequired),
            Text('${context.loc.hydrus.addTagsToFile} ${context.loc.hydrus.addUrls}.'),
          ],
        ),
        leadingIcon: Icons.error_outline,
        leadingIconColor: Colors.red,
        sideColor: Colors.red,
      );

      Logger.Inst().log(
        e.toString(),
        'HydrusHandler',
        'addURL',
        LogTypes.exception,
        s: s,
      );
    }
    return fetched;
  }

  Future getAccessKey() async {
    final String url = '${booru.baseURL}/request_new_permissions?name=LoliSnatcher&basic_permissions=[3,0,2]';
    Logger.Inst().log('Requesting key: $url', 'HydrusHandler', 'getAccessKey', LogTypes.booruHandlerInfo);
    try {
      final response = await DioNetwork.get(
        url,
        headers: {
          ...super.getHeaders(),
          if (booru.apiKey?.isNotEmpty == true) 'Hydrus-Client-API-Access-Key': booru.apiKey,
        },
      );
      if (response.statusCode == 200) {
        final parsedResponse = response.data;
        Logger.Inst().log(
          "Key Request Successful: ${parsedResponse['access_key']}",
          'HydrusHandler',
          'getAccessKey',
          LogTypes.booruHandlerInfo,
        );
        return parsedResponse['access_key'].toString();
      } else {
        Logger.Inst().log(
          'Key Request Failed: ${response.statusCode}',
          'HydrusHandler',
          'getAccessKey',
          LogTypes.booruHandlerInfo,
        );
        Logger.Inst().log(response.data, 'HydrusHandler', 'getAccessKey', LogTypes.booruHandlerInfo);
      }
    } catch (e, s) {
      Logger.Inst().log(
        e.toString(),
        'HydrusHandler',
        'getAccessKey',
        LogTypes.exception,
        s: s,
      );
    }
    return '';
  }

  Stream<Map<String, dynamic>> addURLs(
    List<BooruItem> items, {
    int cooldownMs = 250,
    bool usePostUrl = false,
    CancelToken? cancelToken,
    String? sourceBooruName,
  }) async* {
    int sent = 0;
    final List<BooruItem> failed = [];
    final List<BooruItem> cancelled = [];

    for (final item in items) {
      if (cancelToken?.isCancelled == true) {
        cancelled.addAll(items.skip(sent + failed.length + cancelled.length));
        break;
      }

      try {
        String? derivedSource;
        try {
          final uri = Uri.parse(usePostUrl ? item.postURL : item.fileURL);
          derivedSource = uri.host.replaceFirst('www.', '');
        } catch (_) {}

        final String url = '${booru.baseURL}/add_urls/add_url';
        await DioNetwork.post(
          url,
          headers: {
            HttpHeaders.contentTypeHeader: 'application/json',
            if (booru.apiKey?.isNotEmpty == true) 'Hydrus-Client-API-Access-Key': booru.apiKey,
          },
          data: {
            'url': usePostUrl ? item.postURL : item.fileURL,
            'filterable_tags': item.tagsList.map((t) => t.fullString).toList(),
            'service_keys_to_additional_tags': {
              '6c6f63616c2074616773': [
                'unchecked',
                if (derivedSource != null) 'site:$derivedSource',
              ],
            },
          },
          cancelToken: cancelToken,
        );
        sent++;
      } on DioException catch (e) {
        if (e.type == DioExceptionType.cancel) {
          cancelled.addAll(items.skip(sent + failed.length + cancelled.length));
          break;
        }
        Logger.Inst().log(e.toString(), 'HydrusHandler', 'addURLs', LogTypes.exception);
        failed.add(item);
      } catch (e, s) {
        Logger.Inst().log(e.toString(), 'HydrusHandler', 'addURLs', LogTypes.exception, s: s);
        failed.add(item);
      }

      yield {'sent': sent};

      if (cooldownMs > 0) {
        await Future.delayed(Duration(milliseconds: cooldownMs));
      }
    }

    yield {
      'sent': sent,
      'failed': failed,
      'cancelled': cancelled,
    };
  }

  @override
  String makeTagURL(String input) {
    return '${booru.baseURL}/add_tags/search_tags?search=${Uri.encodeComponent(input)}&tag_display_type=display';
  }

  @override
  List parseTagSuggestionsList(dynamic response) {
    final Map<String, dynamic> parsedResponse = response.data is String ? jsonDecode(response.data) : response.data;
    return parsedResponse['tags'] ?? [];
  }

  @override
  TagSuggestion? parseTagSuggestion(dynamic responseItem, int index) {
    final String tag = responseItem['value'] ?? '';
    if (tag.isEmpty) return null;

    return TagSuggestion(
      tag: tag,
      count: responseItem['count'] ?? 0,
    );
  }

  @override
  String makeURL(String tags) {
    if (tags.trim().isEmpty) {
      tags = '*';
    }

    int sortType = -1;
    bool ascending = false;

    final List<String> parts = tags.split(',').map((t) => t.trim()).toList();

    final List<String> filteredParts = [];
    for (final part in parts) {
      if (part.startsWith('sort:')) {
        sortType = getSortType(part.substring(5).trim());
      } else if (part == 'order:asc') {
        ascending = true;
      } else if (part == 'order:desc') {
        ascending = false;
      } else {
        filteredParts.add(part);
      }
    }

    final List<dynamic> tagList = filteredParts.map((part) {
      if (part.contains(' OR ')) {
        return part.split(' OR ').map((t) => t.trim()).toList();
      }
      return part;
    }).toList();

    final String encodedTags = Uri.encodeComponent(jsonEncode(tagList));
    return '${booru.baseURL}/get_files/search_files?tags=$encodedTags'
        '${sortType > -1 ? "&file_sort_type=$sortType" : ""}'
        '&file_sort_asc=$ascending';
  }

  int getSortType(String orderString) {
    switch (orderString) {
      case 'filesize':
        return 0;
      case 'duration':
        return 1;
      case 'importtime':
        return 2;
      case 'filetype':
        return 3;
      case 'random':
        return 4;
      case 'width':
        return 5;
      case 'height':
        return 6;
      case 'ratio':
        return 7;
      case 'numpixels':
        return 8;
      case 'numtags':
        return 9;
      case 'numviews':
        return 10;
      case 'totalviewtime':
        return 11;
      case 'bitrate':
        return 12;
      case 'hasaudio':
        return 13;
      case 'modifiedtime':
        return 14;
      case 'framerate':
        return 15;
      case 'framecount':
        return 16;
      case 'lastviewed':
        return 17;
      case 'archivetime':
        return 18;
      case 'hashhex':
        return 19;
      default:
        return -1;
    }
  }
}
