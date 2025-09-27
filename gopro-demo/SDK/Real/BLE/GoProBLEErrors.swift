import Foundation

enum GoProBLEError: Error {
    case invalidRequest
    case invalidResponse
    case networkError
    case responseError
}
