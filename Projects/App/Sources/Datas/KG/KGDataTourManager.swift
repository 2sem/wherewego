//
//  KGDataTourManager.swift
//  wherewego
//
//  Created by 영준 이 on 2017. 3. 22..
//  Copyright © 2017년 leesam. All rights reserved.
//

import Foundation
import CoreLocation
import UIKit
import LSExtensions

class KGDataTourManager: NSObject {    
    static private(set) var shared = KGDataTourManager();
    private(set) var currentPage = 0;
    typealias TourListCompletionHandler = (_ page: Int, _ items: [KGDataTourInfo], _ total: Int, _ error: NSError?) -> Void
    typealias TourDetailCompletionHandler = (_ info: KGDataTourInfo?, _ error: NSError?) -> Void
    
    var queueGroup  : DispatchGroup = DispatchGroup();
    private var lastListRequest : KGDataTourListRequest?;
    
    func requestList(request req: KGDataTourListRequest, completion:  @escaping TourListCompletionHandler){
        UIApplication.shared.isNetworkActivityIndicatorVisible = true;
        URLSession.shared.dataTask(with: req.urlRequest) { (resData, res, error) in
            UIApplication.offNetworking();

            guard error == nil else{
                // Must still call completion — callers (TourListViewModel)
                // key isLoading/isFetchingNext resets off this callback
                // firing; skipping it here left those flags stuck true
                // forever on a network error.
                completion(0, [], 0, error as NSError?);
                return;
            }

            let status = (res as? HTTPURLResponse)?.statusCode ?? 0;
            guard (200..<300).contains(status) else {
                completion(0, [], 0, NSError(domain: "TourAPI.HTTP", code: status));
                return;
            }

            do{
                /*
                 "response":{"header":{"resultCode":"0000",\"resultMsg":"OK"},"body":{"items":{"item":[{...}, {...}, {...}]
                 */
                let json = try JSONSerialization.jsonObject(with: resData ?? Data()) as? [String : AnyObject];
                let response = json?["response"] as? [String : AnyObject];
                let header = response?["header"] as? [String : AnyObject];
                let resultCode = (header?["resultCode"] as? NSNumber)?.intValue
                    ?? (header?["resultCode"] as? String).flatMap { Int($0) };
                // TourAPI uses result 03 for a legitimate no-data response.
                if resultCode == 3 {
                    completion(0, [], 0, nil);
                    return;
                }
                guard resultCode == 0, let body = response?["body"] as? [String : AnyObject] else {
                    completion(0, [], 0, NSError(domain: "TourAPI.Response", code: resultCode ?? -1));
                    return;
                }

                let container = body["items"] as? [String : AnyObject];
                let item = container?["item"];
                let items = item as? [[String : AnyObject]] ?? (item as? [String : AnyObject]).map { [$0] } ?? [];
                var tourInfos : [KGDataTourInfo] = [];
                for item in items{
                    tourInfos.append(KGDataTourInfo(item));
                }

                // pageNo and totalCount are in body, not header
                let pageNo = (body["pageNo"] as? NSNumber)?.intValue ?? 0;
                guard let totalCount = (body["totalCount"] as? NSNumber)?.intValue ?? (body["totalCount"] as? String).flatMap({ Int($0) }),
                      (totalCount == 0 || !items.isEmpty) else {
                    completion(0, [], 0, NSError(domain: "TourAPI.Response", code: -1));
                    return;
                }

                print("tour infos - \(tourInfos.count) - pageNo[\(pageNo)] totalCount[\(totalCount)]");

                completion(pageNo, tourInfos, totalCount, nil);
            }catch let error{
                completion(0, [], 0, error as NSError);
            }
        }.resume();
    }

    func requestList(locale : Locale = Locale.current, type : KGDataTourInfo.ContentType? = nil, location : CLLocationCoordinate2D, radius : UInt, completion:  @escaping TourListCompletionHandler) -> KGDataTourListRequest?{
        //request
        //numOfRows : max result for a row
        //pageNo : page number to get
        //arrange : sort kind
        // - A : default, sort by title
        // - B : sort by view count
        // - C : sort by last modified
        // - D : sort by date
        // - E : sort by distance **
        //* MobileOS : os for device
        // - IOS : iPhone
        // - AND : Android
        // - WIN : Windows Phone
        // - ETC : etc
        //* MobileApp : Service Name or App Name
        //* mapX : X Coordinate
        //* mapY : Y Coordinate
        //* radius : search distance (max : 20000m = 20km)
        
        //response - header
        //resultCode : result code
        //resultMsg : msg for result code
        //numOfRows : max result for a row
        //pageNo : received page number
        //totalCount : total record count
        //resposse - item
        //addr1 : simple address
        //addr2 : additional address
        //areacode : location id
        //booktour : this item in the school book?(1: true, 0: false)
        //cat1 : first category
        //cat2 : second category
        //cat3 : third category
        //contentid : Contend Id(item id?)
        //contenttypeid : content kind id
        //createdtime : registered time
        //dist : distance to this item from (mapX, mapY)
        //firstimage : original
        //firstimage2 : thumbnail
        //mapx : item coordinate x
        //mapy : item coordinate y
        //mlevel : map level
        //modifiedtime : last modified time
        //readcount : count this item is read
        //sigunucode : code for city, town
        //tel : item's phone number
        //title : item's name
        
        /*
         {\"items\":{\"item\":[{\"addr1\":\"경상북도 경주시 불국신택지1길 31\",\"addr2\":\"(진현동)\",\"areacode\":35,\"cat1\":\"A03\",\"cat2\":\"A0302\",\"cat3\":\"A03020200\",\"contentid\":131706,\"contenttypeid\":28,\"createdtime\":20040225000000,\"dist\":33,\"firstimage\":\"http:\\/\\/tong.visitkorea.or.kr\\/cms\\/resource\\/96\\/1891396_image2_1.jpg\",\"firstimage2\":\"http:\\/\\/tong.visitkorea.or.kr\\/cms\\/resource\\/96\\/1891396_image3_1.jpg\",\"mapx\":129.3236455903,\"mapy\":35.7845210292,\"mlevel\":6,\"modifiedtime\":20170207112238,\"readcount\":24485,\"sigungucode\":2,\"title\":\"계림유스호스텔\"}
         */
        
        let req = KGDataTourListRequest(locale: locale, type: type, location : location, radius : radius);
        
        self.requestList(request: req, completion: completion);
        
        return req;
    }
    
    func requestDetail(request req: KGDataTourDetailRequest, completion:  @escaping TourDetailCompletionHandler){
        print("request \(req.urlRequest)");
        
        UIApplication.onNetworking();
        URLSession.shared.dataTask(with: req.urlRequest) { (resData, res, error) in
            UIApplication.offNetworking();

            let resultString = String(data: resData ?? Data(), encoding: .utf8);
            guard error == nil else{
                print("fail response \(error.debugDescription) - \(resultString ?? "") - \(res?.description ?? "")");
                return;
            }
            
            print("succ response \(error.debugDescription) - \(resultString ?? "") - \(res?.description ?? "")");
            
            do{
                /*
                 "response":{"header":{"resultCode":"0000",\"resultMsg":"OK"},"body":{"items":{"item":[{...}, {...}, {...}]
                 */
                print("start parsing json");
                var json = try JSONSerialization.jsonObject(with: resData ?? Data(), options: JSONSerialization.ReadingOptions.allowFragments) as? [String : AnyObject] ?? [:];
                var response = json["response"] as? [String : AnyObject] ?? [:];
                //let header = KGDataTourResponseHeader(response["header"] as? [String : AnyObject] ?? [:]);
                
                var body = response["body"] as? [String : AnyObject] ?? [:];
                let items = body["items"] as? [String : AnyObject] ?? [:];
                let rawItem = items["item"];
                var item : [String : AnyObject] = [:];
                if let arr = rawItem as? [[String : AnyObject]]{
                    item = arr.first ?? [:];
                }else if let single = rawItem as? [String : AnyObject]{
                    item = single;
                }

                let tourInfo : KGDataTourInfo? = item.isEmpty ? nil : KGDataTourInfo(item);
                print("tour detail info - \(tourInfo?.description ?? "") - response[\(response)] body[\(body)]");
                
                //pageNo : received page number
                //totalCount : total record count
                
                completion(tourInfo, nil);
            }catch let error{
                print("json error - \(error)");
                completion(nil, error as NSError);
            }
            }.resume();
    }
    
    @discardableResult
    func requestDetail(locale : Locale = Locale.current, contentId: Int, needDefault: Bool = false, completion:  @escaping TourDetailCompletionHandler) -> KGDataTourDetailRequest?{
        var req = KGDataTourDetailRequest(locale: locale, id : contentId);
        req.needDefault = needDefault;

        self.requestDetail(request: req, completion: completion);

        return req;
    }

    func requestDetailImages(locale: Locale = Locale.current, contentId: Int) async throws -> [KGDataTourImage] {
        let req = KGDataTourDetailImageRequest(locale: locale, contentId: contentId);
        print("request \(req.urlRequest)");
        let (data, _) = try await URLSession.shared.data(for: req.urlRequest);
        let json = try JSONSerialization.jsonObject(with: data, options: .allowFragments) as? [String: AnyObject] ?? [:];
        let body = (json["response"] as? [String: AnyObject] ?? [:])["body"] as? [String: AnyObject] ?? [:];
        let itemsContainer = (body["items"] as? [String: AnyObject] ?? [:]);
        // KTO API returns a single object instead of array when there is exactly one item
        var itemArray: [[String: AnyObject]] = [];
        if let arr = itemsContainer["item"] as? [[String: AnyObject]] {
            itemArray = arr;
        } else if let single = itemsContainer["item"] as? [String: AnyObject] {
            itemArray = [single];
        }
        let images: [KGDataTourImage] = itemArray.compactMap {
            guard let str = $0["originimgurl"] as? String, let url = URL(string: str) else { return nil };
            let name = $0["imgname"] as? String;
            return KGDataTourImage(url: url, name: name);
        };
        print("detail images count - \(images.count)");
        return images;
    }
}
